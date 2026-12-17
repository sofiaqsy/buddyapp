import SwiftUI
import CoreLocation
import UIKit

// MARK: – INICIO
// Calm, trustworthy dashboard. The user's home base between adventures.

/// Desde dónde se construye el próximo Help Request en el composer de Home.
/// Lo decide el GPS (ver effectiveHomeContext); .trip solo queda como reserva
/// para cuando no hay ubicación resuelta, y lleva el journey.id porque puede
/// haber más de un trip vivo.
enum HomeContext: Equatable {
    case currentLocation
    case trip(String)
}

/// La rama del Home que se dibujó la última vez (con viaje o general). Es una
/// PISTA para el primer dibujo, nunca la verdad: no guarda datos del viaje, así
/// que nada viejo se muestra como información del viaje. Solo permite no
/// esperar a /travelers/me/journeys cuando lo más probable es que la rama no
/// cambie; la respuesta del servidor sigue decidiendo.
enum PistaHome {
    enum Rama: String { case viaje, general }

    private static let clave = "home.ultimaRama"
    /// Una pista de hace más de una semana ya no dice nada del usuario de hoy.
    private static let vigencia: TimeInterval = 7 * 24 * 3600

    static func leer() -> Rama? {
        #if DEBUG
        // -pistaHome viaje|general|ninguna: fuerza la pista para probar los
        // cuatro casos de arranque sin depender de lo guardado.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-pistaHome"), i + 1 < args.count {
            return Rama(rawValue: args[i + 1])
        }
        #endif
        guard let d = UserDefaults.standard.dictionary(forKey: clave),
              let r = (d["rama"] as? String).flatMap(Rama.init(rawValue:)),
              let at = d["at"] as? Double,
              Date().timeIntervalSince1970 - at < vigencia else { return nil }
        return r
    }

    static func guardar(_ rama: Rama, tripId: String?) {
        var d: [String: Any] = ["rama": rama.rawValue, "at": Date().timeIntervalSince1970]
        if let tripId { d["tripId"] = tripId }
        UserDefaults.standard.set(d, forKey: clave)
    }

    static func borrar() { UserDefaults.standard.removeObject(forKey: clave) }
}

struct InicioView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject var routeStore: RouteStore
    @EnvironmentObject var locationService: LocationService
    @State private var navPath = NavigationPath()
    @State private var showPendingContactSheet  = false
    @State private var isFindingBuddy           = false   // creando/reusando trip en background
    @State private var isActivatingNextTrip     = false   // evita doble-tap en "Activar" siguiente viaje
    @State private var homeBuddyCount           = 0
    @State private var homeCommunityContext: APIPlaceContext? = nil
    @State private var homeHelpSeed: (category: String, description: String?)? = nil  // categoría elegida en Home
    @State private var confirmedHelpSeed: (category: String, description: String?)? = nil  // seed confirmado para la sheet
    /// Drives the home-help sheet. Non-nil = sheet open. Atom­ically carries
    /// both destinationId and the optional seed so SwiftUI never renders the
    /// sheet content with a nil destination (avoids blank-screen race).
    @State private var homeHelpSheet: HomeHelpItem? = nil
    /// Resolución de ubicación del backend (LocationResolver: polígono → radio).
    /// Única fuente de verdad para "Estás en X" y el destino del CTA del Home.
    /// Reemplaza al viejo nearestDestination (5 destacados + radio 50 km), que
    /// podía elegir un destino vecino equivocado (ej: La Merced estando en Villa Rica).
    @State private var resolvedLocation: APILocationResolution? = nil
    /// La pista con la que arrancó esta sesión del Home (se lee una vez).
    @State private var pistaInicial: PistaHome.Rama? = PistaHome.leer()
    /// Ya respondió /travelers/me/journeys en esta sesión.
    @State private var viajesConfirmados = false
    /// Ya se intentó resolver la ubicación (con resultado, sin cobertura, sin
    /// red o sin permiso: cualquier desenlace cuenta).
    @State private var resolucionIntentada = false
    /// Buddy cuyo perfil se está mirando desde "Comunidad viva".
    @State private var pulseProfileTarget: PulseProfileTarget? = nil
    @State private var destinations: [APIDestination] = []
    /// El destino resuelto completo (portada y eslogan), pedido por id.
    @State private var heroDestination: APIDestination? = nil
    @State private var pendingJourney: APIJourney? = nil
    @State private var activeJourney: APIJourney? = nil
    @State private var liveJourneys: [APIJourney] = []   // active + planning, para swipe
    @State private var currentTripPage = 0
    @State private var activeMatch: APIMatch? = nil
    /// Solicitud propia todavía sin buddy. Es el otro estado que el Home tiene
    /// que saber contar: no hay match que mostrar, pero hay algo en curso y
    /// abandonar la pantalla no lo cancela. Sin esto el Home se dibuja como si
    /// el viajero no hubiera pedido nada.
    @State private var openRequest: APIHelpRequest? = nil
    @State private var pioneerConfirmation: String? = nil   // banner tras auto-crear request en lugar sin buddies
    /// Chat abierto desde la card "Tu buddy asignado" (paridad con Android).
    @State private var homeChatTarget: ChatStore.ConnectionItem? = nil
    @State private var isLoadingData = true
    /// Con -forceSkeleton en los argumentos, el esqueleto se queda a la vista.
    /// Sin esto dura unas decenas de milisegundos (los spots vienen de cache),
    /// así que no había forma de revisarlo en el simulador.
    private var mostrandoEsqueleto: Bool {
        #if DEBUG
        isLoadingData || ProcessInfo.processInfo.arguments.contains("-forceSkeleton")
        #else
        isLoadingData
        #endif
    }
    @State private var loadDataFailed = false
    @State private var loadDataTask: Task<Void, Never>? = nil
    @State private var refreshStateTask: Task<Void, Never>? = nil
    /// Carrusel de spots. Vive en SpotsStore: una sola petición, cache en disco
    /// y un fallo nunca vacía la lista buena.
    @ObservedObject private var spotsStore = SpotsStore.shared
    /// Foto del carrusel en zoom: mientras dura, el Home no scrollea.
    @ObservedObject private var carouselZoom = CarouselZoomState.shared
    /// Los lugares que el Home muestra. En Debug se pueden recortar por
    /// argumento para probar los casos de borde sin depender de los datos:
    ///   -feedCases 0   → sin recomendaciones
    ///   -feedCases 1   → un solo lugar (con todas sus fotos)
    ///   -feedCases N   → los N primeros lugares
    /// Sin el argumento, y siempre en Release, es la lista tal cual.
    private var exploreCards: [APIPlaceCard] {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-feedCases"), i + 1 < args.count,
           let n = Int(args[i + 1]) {
            return Array(spotsStore.spots.prefix(n))
        }
        #endif
        return spotsStore.spots
    }
    @State private var recentHelp: [APIRecentHelp] = []   // comunidad viva (destino activo)
    @State private var recentHelpByDest: [String: [APIRecentHelp]] = [:]  // por cada trip vivo
    @State private var isLoadingRecentHelp = false        // anti re-entrada
    @State private var recentHelpDestId: String? = nil    // último destino cargado
    @State private var recentHelpLoadedAt: Date? = nil    // throttle de refetch
    /// Sube con cada re-tap del tab Inicio: el composer lo lee para rehacer el
    /// orden de las recomendaciones (ver reshuffleToken).
    @State private var reshuffleToken = 0
    @State private var lastLoadDataAt: Date? = nil
    @State private var lastRefreshTripStateAt: Date? = nil // throttle scenePhase refresh (30s)
    @State private var lastCommunityContextLocation: CLLocation? = nil // gate GPS → resolve
    @State private var lastCommunityContextAt: Date? = nil
    /// Aviso "Ahora en X" cuando el destino resuelto CAMBIA. Sin esto el
    /// contenido se reemplazaba solo y parecía un fallo, no una reacción.
    @State private var locationChangeMessage: String? = nil
    @State private var showLocationChangeToast = false
    /// Coordenadas y momento de la última resolución REAL contra el backend.
    @State private var lastResolveLocation: CLLocation? = nil
    @State private var lastResolveAt: Date? = nil

    /// Cuánto hay que moverse para volver a preguntar. 150 m distingue
    /// "cambié de zona" del ruido del GPS urbano (rebotes de 20-50 m entre
    /// edificios) sin esperar a que cruces medio pueblo.
    /// Cuánto hay que moverse para volver a preguntarlo TODO: destino
    /// resuelto y spots del carrusel. 150 m distingue "me moví" del ruido del
    /// GPS urbano (rebotes de 20-50 m entre edificios).
    ///
    /// Un solo umbral y no dos. Antes los spots usaban 500 m, con el
    /// razonamiento de que "cambian más despacio que el destino". Es al revés:
    /// el destino (Breña) es el mismo durante kilómetros, mientras que el
    /// lugar más cercano cambia en decenas de metros — con El encanto a 37 m y
    /// Cafetería Rosal a 75 m, caminar una cuadra ya cambia cuál va primero.
    /// Con umbrales distintos el Home quedaba a medias: la ubicación se
    /// actualizaba y el carrusel se quedaba en la lista de la esquina anterior.
    private static let locationRefreshMeters: CLLocationDistance = 150

    @State private var pendingNavToDetail = false
    @State private var hasLoaded = false
    @State private var showActivateNextTripAlert = false
    @State private var skipNextRefresh = false
    @ObservedObject private var chatStore = ChatStore.shared
    @ObservedObject private var placeDeepLink = PlaceDeepLink.shared
    @EnvironmentObject private var authState: AuthState
    @EnvironmentObject private var router: AppRouter
    /// IdentitySheet para el flujo de registro progresivo
    @State private var showIdentitySheet = false
    /// Acción pendiente que se ejecuta después de que el usuario se autentique
    @State private var pendingIdentityAction: (() -> Void)? = nil
    /// Journey activo en el sheet de contacto — presentar con .sheet(item:) elimina el race con isPresented.
    @State private var contactSheetJourney: APIJourney? = nil
    /// Copia del journey para el onDismiss (item ya es nil cuando onDismiss dispara).
    @State private var lastContactSheetJourney: APIJourney? = nil

    private var pendingReply: Bool {
        chatStore.connections
            .first { ["accepted","active"].contains($0.match.status) }?
            .pendingReply ?? false
    }

    // Firma del estado de matches del viajero — cambia cuando un buddy acepta o
    // se cierra un apoyo. Dispara la actualización en vivo del card.
    private var travelerMatchSignature: String {
        chatStore.connections
            .filter { !$0.isBuddyRole }
            .map { "\($0.match.id):\($0.match.status)" }
            .sorted()
            .joined(separator: "|")
    }

    // Prueba social: nombre del último buddy que ayudó en este destino
    private var recentHelperFirstName: String? {
        guard let full = recentHelp.first?.buddy?.fullName else { return nil }
        return full.components(separatedBy: " ").first?.capitalized
    }

    // Destino activo. Ya NO decide el feed de historias: la ubicación manda y el
    // destino queda como etiqueta. Se conserva para quien lo siga necesitando.
    private var myDestinationId: String? {
        let j = activeJourney ?? pendingJourney
        return j?.destination?.id ?? j?.destinationId
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            scrollContent
        }
        .onChange(of: navPath.count) { _, c in AppRouter.shared.tabDepth[.inicio] = c }
        // Ir a Negocios desde Conexiones: cierra lo que esté abierto encima de Inicio.
        .onReceive(AppRouter.shared.$pendingInicioNegocios) { if $0 { navPath = NavigationPath() } }
        .overlay(alignment: .bottom) {
            if let msg = pioneerConfirmation {
                HStack(spacing: Spacing.sm) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.brand)
                    Text(msg)
                        .font(BT.footnote)
                        .foregroundStyle(Color.ink)
                    Spacer()
                    Button { withAnimation { pioneerConfirmation = nil } } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.inkMuted)
                    }
                }
                .padding(Spacing.md)
                .background(Color.sandLight)
                .clipShape(RoundedRectangle(cornerRadius: Radius.md))
                .shadow(color: .black.opacity(0.1), radius: 8, y: 4)
                .padding(.horizontal, Spacing.edge)
                .padding(.bottom, Spacing.md)
                .safeAreaPadding(.bottom)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                        withAnimation { pioneerConfirmation = nil }
                    }
                }
            }
        }
        // El Home siguiendo al viajero tiene que NOTARSE. Sin este aviso el
        // contenido se reemplaza solo y se lee como un fallo de carga.
        .toast(isPresented: $showLocationChangeToast, message: locationChangeMessage ?? "")
        .onReceive(NotificationCenter.default.publisher(for: .journeyActivated)) { _ in
            navPath = NavigationPath()
            pendingNavToDetail = true
            Task { await quickLoadForDetail() }
        }
        .onChange(of: routeStore.isReady) { _, ready in
            guard ready, pendingNavToDetail, activeJourney != nil else { return }
            pendingNavToDetail = false
            router.switchTo(.inicio)
            navPath.append("tripDetail")
        }
        .sheet(item: $contactSheetJourney, onDismiss: {
            confirmedHelpSeed = nil
            // Optimistic: si ya tenemos un journey capturado (puede ser planning)
            // mostrarlo de inmediato; refreshTripState lo confirmará con el status real.
            if activeJourney == nil, let j = lastContactSheetJourney {
                activeJourney = j
                liveJourneys  = [j]
            }
            lastContactSheetJourney = nil
            Task { await refreshTripState() }
        }) { journey in
            let _ = dlog("🟡 [sheet:contact] render — journey=\(journey.id)")
            ContactarBuddyView(
                journey: journey,
                initialRequest: confirmedHelpSeed,
                onCancelled: {
                    // Usuario canceló sin aceptar buddy → cancelar el journey
                    let jid = journey.id
                    Task {
                        do {
                            try await APIClient.shared.updateJourneyStatus(journeyId: jid, status: "cancelled")
                        } catch {
                            dlog("⚠️ [onCancelled] updateJourneyStatus(cancelled) falló: \(error)")
                        }
                    }
                    activeJourney  = nil
                    pendingJourney = nil
                    liveJourneys   = []
                    contactSheetJourney = nil
                }
            )
        }
        // Flujo de la Home SIN trip previo: se pide ayuda solo con el destino.
        // El Trip se crea recién cuando un buddy ACEPTA (backend). Si se cancela
        // y nadie acepta, no queda ningún trip huérfano.
        .sheet(item: $homeHelpSheet, onDismiss: {
            homeHelpSeed = nil
            Task { await refreshTripState() }
        }) { item in
            let destName = item.journey?.destination?.name ?? resolvedLocation?.destinationName
            ContactarBuddyView(
                journey: item.journey,
                destinationId: item.destinationId,
                destinationName: destName,
                initialRequest: item.seed,
                startsConversation: item.startsConversation
            )
        }
        .sheet(isPresented: $showPendingContactSheet) {
            let _ = dlog("🟡 [sheet:pending] render — pendingJourney=\(pendingJourney?.id ?? "nil")")
            if let journey = pendingJourney {
                ContactarBuddyView(journey: journey, preselectedCategory: "transport")
            }
        }
        // Chat desde la card "Tu buddy asignado" — mismo patrón que Conexiones
        .sheet(item: $homeChatTarget, onDismiss: {
            Task { await chatStore.load(); await refreshTripState() }
        }) { item in
            if let journey = SyntheticJourney.make(for: item.match) {
                BuddyChatView(match: item.match, journey: journey).equatable()
            }
        }
        // GPS cambió → re-resolver ubicación y recargar los spots de la zona.
        .onChange(of: locationService.userLocation) { _, loc in
            // CLLocation es clase: cada fix del GPS es instancia nueva aunque el
            // usuario no se haya movido, así que este onChange dispara en cada
            // tick. El gate es por DISTANCIA: antes tenía además `|| age > 60`,
            // que golpeaba el backend cada minuto aunque el viajero estuviera
            // quieto, y aun así no reaccionaba antes cuando se movía de verdad.
            // Lo único que justifica repetir por tiempo es no tener todavía una
            // resolución — ahí sí conviene reintentar.
            guard let loc else { return }

            // EN CADA FIX, sin puerta: reordenar los spots que ya están en
            // memoria. El carrusel tiene las coordenadas de cada lugar, así
            // que saber cuál queda más cerca ahora no necesita red. Esto es lo
            // que hace que la lista se mueva CONTIGO en vez de a saltos: entre
            // Cafetería Rosal (14 m) y El encanto (54 m) media cuadra ya cambia
            // el orden, y esperar a la siguiente petición para reflejarlo hacía
            // que pareciera que el Home no se entera.
            if let estable = locationService.stableLocation {
                resortSpots(from: estable)
            }

            // La RED sí va con puerta. CLLocation es clase: cada fix es una
            // instancia nueva aunque no te muevas, así que sin esto habría una
            // petición por tick.
            let moved = lastCommunityContextLocation.map { loc.distance(from: $0) } ?? .greatestFiniteMagnitude
            let age   = Date().timeIntervalSince(lastCommunityContextAt ?? .distantPast)
            let needsRetry = resolvedLocation == nil && age > 30
            guard moved > Self.locationRefreshMeters || needsRetry else { return }
            // Ojo con Int(moved): sin consulta previa, `moved` es
            // .greatestFiniteMagnitude y convertirlo a Int NO devuelve un
            // número grande, aborta el proceso. Solo se formatea cuando hay
            // una distancia real que contar.
            let desde = lastCommunityContextLocation == nil ? "primer fix" : "\(Int(moved))m"
            dlog("🏠 [gps] \(desde) desde la última consulta → refresco ubicación + spots")
            lastCommunityContextLocation = loc
            lastCommunityContextAt = Date()
            // El bootstrap se registra ANTES de lanzar las dos peticiones de
            // abajo: si no, el feed (place-shares) salía por su cuenta y otra
            // vez dentro del bootstrap. Con esto el feed espera al viaje único
            // y se sirve de él.
            let (la, lo) = (loc.coordinate.latitude, loc.coordinate.longitude)
            Task {
                await HomeBootstrap.shared.preparar(lat: la, lng: lo)
                Task { await refreshHomeCommunityContext() }

                // Refetch: puede haber spots nuevos que antes quedaban fuera del
                // radio de la consulta. El reorden de arriba solo mueve los que ya
                // tenemos; esto trae los que aún no conocemos.
                Task { await refreshSpotsForLocation() }
            }
        }
        // La pista se guarda solo con la rama CONFIRMADA: viajes respondidos y
        // ubicación intentada. Antes de eso la rama puede ser provisoria.
        .onChange(of: "\(ramaActual.rawValue)|\(viajesConfirmados)|\(resolucionIntentada)", initial: true) { viejo, _ in
            dlog("🧭 [rama] \(ramaActual.rawValue) (pista=\(pistaInicial?.rawValue ?? "ninguna"), viajes=\(viajesConfirmados ? "ok" : "…"), ubicación=\(resolucionIntentada ? "ok" : "…")) a los \(Cronometro.desdeArranque())ms")
            guard viajesConfirmados, resolucionIntentada else { return }
            PistaHome.guardar(ramaActual, tripId: effectiveTripJourney?.id)
        }
        .onChange(of: authState.isLoggedIn) { _, loggedIn in
            if !loggedIn {
                PistaHome.borrar()
                pendingJourney = nil
                activeJourney  = nil
                liveJourneys   = []
                activeMatch    = nil
                recentHelp     = []
                recentHelpByDest = [:]
                pendingIdentityAction = nil
                hasLoaded = false
            } else {
                Task { await loadData() }
            }
        }
        // Registro progresivo: se muestra cuando una acción requiere identidad
        .sheet(isPresented: $showIdentitySheet, onDismiss: {
            // Si el usuario cerró sin autenticarse, descarta la acción pendiente
            if !authState.isLoggedIn { pendingIdentityAction = nil }
        }) {
            IdentitySheet(purpose: HomeRowsView.showsBuddyTools ? .buddy : .profile) {
                // Autenticado: ejecutar la acción que estaba esperando
                pendingIdentityAction?()
                pendingIdentityAction = nil
            }
            .environmentObject(authState)
        }
        // location prompt is rendered inline above the trip card — no alert needed
    }

    // MARK: – Registro progresivo

    /// Ejecuta `action` si el usuario tiene sesión, o muestra el IdentitySheet primero.
    private func requireIdentity(context: String? = nil, then action: @escaping () -> Void) {
        if authState.canRequestHelp {
            action()
        } else {
            pendingIdentityAction = action
            showIdentitySheet = true
        }
    }

    // MARK: – Contexto del Home

    /// "Ubicación actual" disponible = el backend resolvió un destino real para el GPS.
    private var hasCurrentLocationContext: Bool { resolvedLocation != nil }

    /// Contexto del composer. El GPS MANDA: si el backend resolvió un destino
    /// para donde estás, ese es el contexto, haya o no trips vivos.
    ///
    /// Antes había un selector para elegir entre "Ubicación actual" y cada
    /// trip vivo. Se quitó: con el GPS resolviendo bien, el selector aparecía
    /// en cuanto tenías un trip en otra ciudad —un combo encima de "Consulta
    /// con un buddy" para una decisión que el viajero no había pedido tomar.
    /// Dónde estás no es ambiguo, y la app tiene esa información.
    ///
    ///   GPS resuelto        → Ubicación actual
    ///   sin GPS + trip(s)   → el primer trip vivo (mejor eso que nada)
    ///   sin GPS + sin trip  → nil (flujo de permisos/registro existente)
    private var effectiveHomeContext: HomeContext? {
        if hasCurrentLocationContext { return .currentLocation }
        // Con la pista "general", el viaje no se muestra hasta saber si el GPS
        // resuelve: si llegaran los viajes antes que la resolución, el Home
        // pasaría a la rama del viaje y volvería a la general un segundo
        // después, rehaciendo el feed dos veces sin motivo.
        if pistaInicial == .general, !resolucionIntentada { return nil }
        if let first = liveJourneys.first { return .trip(first.id) }
        return nil
    }

    /// La rama que el Home dibuja AHORA.
    private var ramaActual: PistaHome.Rama { effectiveTripJourney != nil ? .viaje : .general }

    /// El journey correspondiente al contexto efectivo, si es de tipo .trip.
    private var effectiveTripJourney: APIJourney? {
        guard case .trip(let jid) = effectiveHomeContext else { return nil }
        return liveJourneys.first { $0.id == jid }
    }

    /// true cuando homeComposer va a pintar algo ARRIBA de CategoryPickerView
    /// (el selector, o locationContext en Case 4). CategoryPickerView ya trae
    /// su propio Spacing.md antes del heading — sin esta bandera, el
    /// contenedor exterior sumaba OTRO Spacing.md incluso cuando no hay nada
    /// que separar (Case 3: sin selector, sin locationContext), dejando un
    /// espacio doble e injustificado encima de "Consulta con un buddy".
    private var homeComposerHasHeaderRow: Bool {
        effectiveHomeContext == nil
    }

    // MARK: – Contexto de ubicación

    /// Solo sin permiso de ubicación: «Activa tu ubicación…». La ciudad («Estás en …»)
    /// vive únicamente en la píldora junto al logo (Keyla, 5 Dic 2026). Lee el estado
    /// que ya existe: no pide ubicación ni consulta nada nuevo.
    @ViewBuilder
    private var locationContext: some View {
        let authorized = locationService.authorizationStatus == .authorizedWhenInUse ||
                         locationService.authorizationStatus == .authorizedAlways
        if !authorized {
            Button {
                Haptic.light()
                switch locationService.authorizationStatus {
                case .denied, .restricted:
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                default:
                    locationService.requestPermission()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "location.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Activa tu ubicación para ver lugares cerca de ti")
                        .font(BT.caption1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.brand.opacity(0.5))
                }
                .foregroundStyle(Color.brand)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: – Find a Buddy (trip automático)

    /// Destino conocido más cercano a la ubicación actual, dentro de su radio.
    /// nil si no hay GPS o estás fuera de cobertura de cualquier destino.
    /// CTA principal: el usuario toca "Buscar un buddy" sin crear un trip a mano.
    /// El destino viene del LocationResolver del backend (resolvedLocation) —
    /// nunca de la lista de destacados. Si no hay resolución, flujo pioneer.
    private func findABuddy() async {
        if let resolved = resolvedLocation {
            await openHelp(forDestinationId: resolved.destinationId)
        } else if let loc = locationService.userLocation {
            await pioneerHelpFlow(category: "general", description: nil, loc: loc)
        } else {
            navPath.append("register")
        }
    }

    /// Flujo pioneer: el lugar no tiene buddies ni destino registrado.
    /// Crea el Journey (GPS → place) y la Request en silencio, luego muestra
    /// un banner de confirmación. El usuario aprende un único botón.
    private func pioneerHelpFlow(category: String, description: String?, loc: CLLocation) async {
        do {
            let journey  = try await APIClient.shared.ensureActiveTripForGPS(lat: loc.coordinate.latitude, lng: loc.coordinate.longitude)
            let _        = try await APIClient.shared.createHelpRequestForJourney(journeyId: journey.id, category: category, description: description)
            let city     = locationService.currentCity ?? "tu zona"
            await MainActor.run {
                withAnimation { pioneerConfirmation = "Registramos tu solicitud en \(city). Te avisaremos cuando haya un buddy disponible." }
                // Navigate to Tu trip tab after creating request
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    router.openMyTrips()
                }
            }
        } catch {
            dlog("❌ [pioneerHelpFlow] error: \(error)")
            await MainActor.run { navPath.append("register") }
        }
    }

    /// Pioneer CON destino resuelto (0 buddies): el trip se crea automático
    /// para ese destino + la solicitud, banner y a "Tu trip" — mismas reglas
    /// que pioneerRegister en Android. No hay nada que "buscar" sin buddies.
    private func pioneerHelpFlow(category: String, description: String?, destinationId: String, cityName: String?) async {
        do {
            let journey = try await APIClient.shared.ensureActiveTrip(destinationId: destinationId)
            let _       = try await APIClient.shared.createHelpRequestForJourney(journeyId: journey.id, category: category, description: description)
            let city    = cityName ?? locationService.currentCity ?? "tu zona"
            await MainActor.run {
                withAnimation { pioneerConfirmation = "Registramos tu solicitud en \(city). Te avisaremos cuando haya un buddy disponible." }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    router.openMyTrips()
                }
            }
        } catch {
            dlog("❌ [pioneerHelpFlow dest] error: \(error)")
            await MainActor.run { navPath.append("register") }
        }
    }

    /// El CTA "Consultar en {ciudad}" del carrusel. No dispara una búsqueda:
    /// abre la conversación. Reutiliza la misma resolución de destino que el
    /// resto del Home (trip elegido → GPS resuelto) para no duplicar reglas.
    private func startConversationFromHome() {
        requireIdentity {
            guard !isFindingBuddy else { return }
            if let trip = effectiveTripJourney,
               let destId = trip.destination?.id ?? trip.destinationId {
                homeHelpSheet = HomeHelpItem(destinationId: destId, seed: nil,
                                             journey: trip, startsConversation: true)
                return
            }
            guard let dest = resolvedLocation else {
                dlog("🔵 [startConversationFromHome] sin destino resuelto → registro")
                navPath.append("register")
                return
            }
            dlog("🔵 [startConversationFromHome] destId=\(dest.destinationId) a los \(Cronometro.desdeArranque())ms")
            homeHelpSheet = HomeHelpItem(destinationId: dest.destinationId, seed: nil,
                                         startsConversation: true)
        }
    }

    /// Abre el flujo de ayuda para un destino — SIN crear trip todavía.
    /// El trip se crea recién cuando un buddy acepta.
    private func openHelp(forDestinationId destId: String) async {
        await MainActor.run {
            dlog("🔵 [openHelp] destId=\(destId)")
            homeHelpSeed = nil
            homeHelpSheet = HomeHelpItem(destinationId: destId, seed: nil)
        }
    }

    /// El usuario eligió categoría/texto DIRECTO en la Home → abre el flujo de
    /// ayuda ya en "buscando" SIN crear trip (se crea al aceptar un buddy).
    private func submitHelpFromHome(category: String, description: String?) async {
        // Un trip elegido explícitamente (selector de contexto) → usar ESE trip,
        // igual que siempre. Con "Ubicación actual" elegida cae al branch de abajo
        // aunque haya un trip vivo — el contexto lo decide el usuario, nunca el GPS
        // en silencio.
        if let activeJourney = effectiveTripJourney {
            // Pioneer: no hay buddies en este lugar → redirigir al tab Tu trip
            if homeCommunityContext?.totalBuddies == 0 {
                dlog("📍 [submitHelpFromHome] pioneer con trip activo → Tu trip tab")
                await MainActor.run { router.openMyTrips() }
                return
            }
            let destIdOpt = activeJourney.destination?.id ?? activeJourney.destinationId
            if let destId = destIdOpt {
                await MainActor.run {
                    homeHelpSheet = HomeHelpItem(
                        destinationId: destId,
                        seed: (category, description),
                        journey: activeJourney
                    )
                }
                return
            }
        }
        // Pioneer con destino resuelto pero SIN buddies: no hay nada que
        // "buscar" — el trip + solicitud se crean automáticamente y se navega
        // a Tu trip (misma regla que Android: pioneerRegister con destino).
        if homeCommunityContext?.totalBuddies == 0, let dest = resolvedLocation {
            dlog("📍 [submitHelpFromHome] pioneer con destino \(dest.destinationName) → crear trip automático")
            await pioneerHelpFlow(category: category, description: description,
                                  destinationId: dest.destinationId, cityName: dest.destinationName)
            return
        }
        // El destino del CTA es el resuelto por el backend — mismo lugar que el
        // usuario ve en "Estás en X" y en el contador de buddies.
        guard let dest = resolvedLocation else {
            if let loc = locationService.userLocation, homeCommunityContext?.totalBuddies == 0 {
                // Pioneer sin trip: crear el trip + request, luego ir a Tu trip
                dlog("📍 [submitHelpFromHome] pioneer sin trip + cat=\(category) → crear trip + Tu trip tab")
                await pioneerHelpFlow(category: category, description: description, loc: loc)
                await MainActor.run { router.openMyTrips() }
            } else if let loc = locationService.userLocation, homeCommunityContext != nil {
                await pioneerHelpFlow(category: category, description: description, loc: loc)
            } else {
                await MainActor.run {
                    homeHelpSeed = (category, description)
                    navPath.append("register")
                }
            }
            return
        }
        await MainActor.run {
            homeHelpSeed  = (category, description)
            homeHelpSheet = HomeHelpItem(destinationId: dest.destinationId, seed: (category, description))
        }
    }

    /// Cuenta de buddies cerca, para el composer de la Home.
    private var scrollContent: some View {
        // Sin ScrollViewReader: el Home ya no se desplaza, así que no hay a
        // dónde llevar el scroll.
        Group {
            scrollBody
                .background(Color.canvas)
                // Keyboard pre-warmer lives in BuddyChatView — InicioView has no knowledge
                // of the keyboard. See KeyboardPrewarmer in ContactarBuddyView.swift.
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: APIJourney.self) { journey in
                    TripDetailGate(journey: journey, match: activeMatch, unreadCount: 0)
                        .environmentObject(routeStore)
                }
                .navigationDestination(for: APIPlaceCard.self) { place in
                    PlaceDestination(card: place, source: .inicio)
                }
                // Detalle de producto o servicio (tableros «Inicio · Detalle…», 2 Dic 2026).
                .navigationDestination(for: ProductDetailRoute.self) { r in ProductDetailView(route: r) }
                .navigationDestination(for: DestinationMapRoute.self) { route in
                    PlaceGuideMapSheet(destinationId: route.destinationId, name: route.name)
                }
                .navigationDestination(for: TravelerProfileRoute.self) { route in
                    TravelerProfileView(travelerId: route.travelerId,
                                        previewName: route.name, previewAvatarUrl: route.avatarUrl)
                }
                .navigationDestination(for: HomeCategoryRoute.self) { route in
                    // Categorías y "Cerca de ti → Ver todos" abren el MAPA
                    // (Keyla, 19 Nov 2026): con filtro de categoría, o todos
                    // los lugares de la zona para Cerca de ti.
                    if let destId = resolvedLocation?.destinationId {
                        PlaceGuideMapSheet(destinationId: destId,
                                           name: route.name,
                                           categoryFilter: route.name == HomeRowsView.nearbyRoute ? nil : route.name)
                    } else {
                        HomeCategoryListView(
                            name: route.name,
                            cards: exploreCards.filter {
                                (route.name == HomeRowsView.nearbyRoute || HomeRowsView.categoryName($0) == route.name)
                                    && ($0.distanceMeters ?? 0) <= (route.name == HomeRowsView.nearbyRoute
                                        ? HomeRowsView.nearbyRadiusMeters : HomeRowsView.localRadiusMeters)
                            }
                        )
                    }
                }
                .navigationDestination(for: String.self) { route in
                    stringDestination(route: route)
                }
                .task {
                    guard !hasLoaded else { return }
                    hasLoaded = true
                    await loadData()
                }
                .onAppear {
                    if hasLoaded {
                        if skipNextRefresh { skipNextRefresh = false; return }
                        // En TabView los tabs ocultos reciben onAppear en re-renders
                        // (p. ej. cada evento de ChatStore mientras chateas). Sin este
                        // gate, refreshTripState escribe estado → re-render → onAppear
                        // → refreshTripState: loop infinito contra el backend.
                        guard router.selectedTab == .inicio else { return }
                        // Cada fix del GPS re-renderiza el Home y TabView vuelve a
                        // mandar onAppear: con 10 s, quieto y con el ruido del GPS,
                        // cada fix disparaba journeys → matches → contexto →
                        // solicitudes → recent-help. 60 s basta para enterarse al
                        // volver de otra pantalla; los cambios reales llegan por
                        // SSE (travelerMatchSignature) y notificaciones.
                        let age = Date().timeIntervalSince(lastRefreshTripStateAt ?? .distantPast)
                        guard age >= 60 else { return }
                        dlog("🔄 [refreshTripState] onAppear (última hace \(Int(age))s)")
                        Task { await refreshTripState() }
                    }
                }
                .onChange(of: placeDeepLink.pending != nil) { _, hasPending in
                    if hasPending, let journey = activeJourney ?? pendingJourney {
                        navPath = NavigationPath()
                        navPath.append(journey)
                    }
                }
                .onChange(of: navPath.count) { old, new in
                    // Al volver de navegación interna solo refrescamos estado del trip
                    // (journeys + match) — loadData completo no es necesario y causa
                    // que el scroll vuelva al top al reasignar publicJourneys.
                    if new == 0 && old > 0 { Task { await refreshTripState() } }
                }
                .onReceive(NotificationCenter.default.publisher(for: .journeyPublished)) { _ in
                    Task { await loadData(force: true, reason: "publicado") }
                    UIAccessibility.post(notification: .announcement, argument: "Historia publicada")
                }
                // Sin toast: acá no se publicó nada, solo cambió el contenido
                // de un lugar que el carrusel ya estaba mostrando.
                .onReceive(NotificationCenter.default.publisher(for: .placePhotosChanged)) { _ in
                    Task { await loadData(reason: "fotos") }
                }
                .onReceive(NotificationCenter.default.publisher(for: .helpCompleted)) { _ in
                    Task { await loadRecentHelp(force: true); await refreshTripState() }
                }
                .onChange(of: travelerMatchSignature) { _, _ in
                    Task { await refreshTripState() }
                }
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active, hasLoaded else { return }
                    // Throttle: don't refresh more than once per 30 seconds
                    let timeSinceLastRefresh = Date().timeIntervalSince(lastRefreshTripStateAt ?? Date.distantPast)
                    guard timeSinceLastRefresh >= 30 else { return }
                    Task { await refreshTripState() }
                }
                .onReceive(NotificationCenter.default.publisher(for: .journeyCancelled)) { _ in
                    skipNextRefresh = true
                    activeJourney  = nil
                    pendingJourney = nil
                    navPath = NavigationPath()
                    Task { await loadData(force: true, reason: "cancelado") }
                }
                // El logo vive ahora dentro de la portada del Home.
                .toolbar(.hidden, for: .navigationBar)
                .onChange(of: heroMemoryKey) { _, _ in rememberHero() }
                .onReceive(NotificationCenter.default.publisher(for: .tabReselected)) { note in
                    guard note.object as? Int == AppTab.inicio.rawValue else { return }
                    if !navPath.isEmpty { navPath = NavigationPath() }
                    reshuffleToken += 1
                    Task { await loadData(force: true, reason: "tab") }
                }
        }
    }

    /// El Home cabe entero en una pantalla y no se desplaza: sin scroll no hay
    /// rebote ni "hay más abajo" que no existe. Lo que se ve —lugares cerca y
    /// el botón de consultar— es todo lo que hay.
    private var scrollBody: some View {
        // La pantalla no se desplaza: el carrusel toma el espacio que sobra
        // después del título, la disponibilidad y "Consultar a buddies", y su
        // tarjeta se calcula de ese alto MEDIDO. Estimar el alto del resto
        // dejaba el botón debajo de la tab bar en algunos móviles.
        homeStack
            .environment(\.exploreFitsScreen, true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { alto in
                dlog("📐 [layout] Home disponible=\(Int(alto))")
            }
    }

    private var homeStack: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 0)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in }


                if loadDataFailed && !isLoadingData {
                    Button {
                        Task { await loadData(force: true, reason: "reintentar") }
                    } label: {
                        Label("No pudimos cargar. Reintentar", systemImage: "arrow.clockwise")
                            .font(BT.footnote)
                            .foregroundStyle(Color.inkMuted)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, Spacing.edge)
                    .padding(.top, Spacing.sm)
                }

                Group {
                    // El esqueleto viejo (cajas grises del Inicio anterior) ya no se usa:
                    // Inicio trae su propia portada oscura mientras carga (13 Dic 2026).
                    if mostrandoEsqueleto && false {
                        // Real components, statically redacted — not a hand-built fake
                        // screen. (Tried .shimmer() on top of the white card surfaces —
                        // its .plusLighter blend mode blew the whole thing out to solid
                        // white. Static redacted reads clean, App Store-style, no risk.)
                        // Same VStack shape as noTripComposer (the state this
                        // almost always resolves to), so when data arrives there's no
                        // layout jump: placeholder bars just turn into real text/icons
                        // in place.
                        // Sin la barra suelta que había arriba: imitaba una fila
                        // de encabezado que en el estado resuelto no existe —el
                        // título vive DENTRO del picker— así que al llegar los
                        // datos desaparecía y todo subía 18pt. El picker ya trae
                        // su propio esqueleto con la silueta del carrusel.
                        // Sin skeletonPulse: su .animation(repeatForever) no
                        // se limitaba a la opacidad — cualquier cambio de
                        // tamaño del subárbol mientras carga entraba en la
                        // misma animación de ida y vuelta, y el bloque de la
                        // foto se encogía y crecía desde una esquina. Un
                        // esqueleto quieto también se lee mejor.
                        HomeRowsSkeleton()
                            .padding(.horizontal, -Spacing.edge)
                    } else {
                        homeComposer
                    }
                }
                .padding(.horizontal, Spacing.edge)
                .padding(.top, 0)
                // El composer ocupa el alto libre: dentro, el carrusel es lo
                // único elástico, así que el sobrante va a la foto y el botón
                // se queda donde debe.
                .frame(maxHeight: .infinity)
                // Loader visible mientras se procesa la intención (flujo pioneer:
                // crear trip + solicitud) — sin esto la pantalla parece congelada.
                .overlay {
                    if isFindingBuddy {
                        HStack(spacing: 10) {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(Color.brand)
                            Text("Registrando tu solicitud…")
                                .font(BT.footnoteBold)
                                .foregroundStyle(Color.ink)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(Color.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.border, lineWidth: 1))
                        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                        .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.15), value: isFindingBuddy)

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Abre la guía del destino resuelto por GPS. Sin trip no hay un APIJourney
    /// que empujar, y el destino tampoco es un spot: necesita su propia ruta.
    private func openResolvedDestinationMap() {
        guard let dest = resolvedLocation else { return }
        navPath.append(DestinationMapRoute(destinationId: dest.destinationId, name: dest.destinationName))
    }

    /// Handler compartido del CategoryPickerView — igual para ambos contextos.
    private func handleComposerRequest(category: String, description: String?) {
        requireIdentity {
            guard !isFindingBuddy else { return }
            isFindingBuddy = true
            Task {
                defer { isFindingBuddy = false }
                await submitHelpFromHome(category: category, description: description)
            }
        }
    }

    /// Composer único de Home. El selector de contexto decide CUÁL de los dos
    /// layouts de abajo se muestra — ya no es "hay trip" lo que manda, es la
    /// elección explícita del usuario (effectiveHomeContext). Sin selección
    /// posible (Case 4: sin GPS y sin trip) se mantiene el flujo de permisos/
    /// registro existente, sin cambios.
    /// Un match activo del viajero es SU buddy, exista o no un trip para él.
    private var activeBuddyFirstName: String? {
        activeMatch.flatMap { m in
            ["accepted", "active", "pending"].contains(m.status)
                ? m.buddy?.fullName?.components(separatedBy: " ").first?.capitalized
                : nil
        }
    }

    private var activeBuddyAvatarUrl: String? {
        activeMatch.flatMap { m in
            ["accepted", "active", "pending"].contains(m.status) ? m.buddy?.avatarUrl : nil
        }
    }

    /// El match visible en el CTA — el mismo criterio que activeBuddyFirstName,
    /// resuelto una vez para no repetir la lista de estados en cada helper.
    private var ctaMatch: APIMatch? {
        activeMatch.flatMap { ["accepted", "active", "pending"].contains($0.status) ? $0 : nil }
    }

    private var ctaConnection: ChatStore.ConnectionItem? {
        ctaMatch.flatMap { m in chatStore.connections.first { $0.id == m.id } }
    }

    private var activeBuddyLastMessage: String? {
        guard let conn = ctaConnection, conn.lastMessage != nil else { return nil }
        return conn.isLastFromMe ? "Tú: \(conn.lastText)" : conn.lastText
    }

    /// Pendiente de respuesta — misma regla que el badge del tab Conexiones.
    private var activeBuddyHasUnread: Bool { ctaConnection?.pendingReply == true }

    /// El chat abre SIEMPRE, directo: ConnectionItem solo necesita el match, así
    /// que no hace falta esperar a que chatStore haya sincronizado este hilo.
    private func openAssignedBuddyChat() {
        guard let match = ctaMatch else { return }
        homeChatTarget = ctaConnection
            ?? ChatStore.ConnectionItem(match: match, lastMessage: nil, unreadCount: 0)
    }

    /// Home Villa Rica (19 Nov 2026): filas horizontales por categoría, con
    /// la paleta Forest & Terracotta. Inspiración: filas tipo catálogo, pero
    /// SIN rankings, sin "Top 10" y sin "porque viste": dentro de cada fila el
    /// orden rota (reshuffleToken). "Cerca de ti" sí va por distancia, que es
    /// un dato, no una preferencia.
    /// Portada del Home: la foto del destino resuelto (Villa Rica ya tiene la
    /// suya en la base). Si no hay, la foto del lugar más cercano.
    /// Nunca la foto de un negocio: si el destino no tiene portada, la
    /// portada es el verde de la marca.
    private var heroImageUrl: String? { freshHeroUrl ?? (lastHeroUrl.isEmpty ? nil : lastHeroUrl) }
    private var freshHeroUrl: String? {
        guard let id = resolvedLocation?.destinationId else { return nil }
        if let url = heroDestination?.coverUrl, !url.isEmpty { return url }
        if let url = destinations.first(where: { $0.id == id })?.coverUrl, !url.isEmpty { return url }
        return nil
    }
    /// La última portada mostrada: mientras Inicio recarga (la ubicación se
    /// vuelve a resolver) la foto se queda, en vez de pasar un segundo por el
    /// verde (Keyla, 24 Nov 2026). También cubre el arranque en frío.
    @SavedSetting("inicio.lastHeroUrl") private var lastHeroUrl = ""
    @SavedSetting("inicio.lastHeroName") private var lastHeroName = ""
    /// Último lema mostrado: al abrir la app ya está, así la tarjeta no salta cuando
    /// llega del servidor (Keyla, 5 Dic 2026).
    @SavedSetting("inicio.lastHeroSlogan") private var lastHeroSlogan = ""
    private var heroMemoryKey: String { (freshHeroUrl ?? "") + "|" + (resolvedLocation?.destinationName ?? "") }
    private func rememberHero() {
        if let url = freshHeroUrl { lastHeroUrl = url }
        if let n = resolvedLocation?.destinationName, !n.isEmpty { lastHeroName = n }
    }

    /// Trae el destino resuelto por id: la lista corta (fetchDestinations, 5)
    /// no siempre lo incluye y no trae el eslogan.
    /// Lejos de Villa Rica el encabezado es Villa Rica: su eslogan también
    /// (Keyla, 2 Dic 2026). El id sale de los lugares de Villa Rica ya cargados.
    private var heroDestinationId: String? {
        let far = locationService.userLocation.map { $0.distance(from: HomeRowsView.villaRicaCenter) <= Double(HomeRowsView.localRadiusMeters) } != true
        if far {
            return spotsStore.spots.first { ($0.destinationName ?? "").localizedCaseInsensitiveContains("Villa Rica") }?.destinationId
                ?? resolvedLocation?.destinationId
        }
        return resolvedLocation?.destinationId
    }

    private func loadHeroCover() async {
        guard let id = heroDestinationId, heroDestination?.id != id else { return }
        if let dest = try? await APIClient.shared.fetchDestination(id: id) {
            heroDestination = dest
            lastHeroSlogan = dest.slogan ?? ""
        }
    }

    @ViewBuilder private var homeComposer: some View {
        HomeRowsView(
            cards: exploreCards,
            // Lejos de Villa Rica o sin ubicación: el hero es Villa Rica (Keyla, 29 Nov 2026).
            placeName: locationService.userLocation.map { $0.distance(from: HomeRowsView.villaRicaCenter) <= Double(HomeRowsView.localRadiusMeters) } != true
                ? "Villa Rica"
                : (resolvedLocation?.destinationName ?? locationService.currentCity ?? (lastHeroName.isEmpty ? nil : lastHeroName)),
            reshuffleToken: reshuffleToken,
            showsLocationPrompt: effectiveTripJourney == nil && effectiveHomeContext == nil,
            locationPrompt: AnyView(locationContext),
            activeBuddyName: activeBuddyFirstName,
            activeBuddyHasUnread: activeBuddyHasUnread,
            onOpenBuddyChat: openAssignedBuddyChat,
            onOpenPlace: { navPath.append($0) },
            onOpenCategory: { navPath.append(HomeCategoryRoute(name: $0)) },
            onOpenProduct: { navPath.append(ProductDetailRoute(card: $0.card, product: $0.product, presId: $0.pres?.id)) },
            heroImageUrl: heroImageUrl,
            heroSlogan: heroDestination?.slogan ?? (lastHeroSlogan.isEmpty ? nil : lastHeroSlogan)
        )
        .padding(.horizontal, -Spacing.edge)
        .task(id: heroDestinationId) { await loadHeroCover() }
    }

    @ViewBuilder private func stringDestination(route: String) -> some View {
        if route == "register" {
            RegisterTripView { journey in
                dlog("🧳 [onJourneyCreated] id=\(journey.id.prefix(8)) dest=\(journey.destination?.name ?? journey.destinationId ?? "?") liveJourneys.before=\(liveJourneys.count)")
                navPath = NavigationPath()
                if homeHelpSeed != nil {
                    dlog("🧳 [onJourneyCreated] path=contactSheet — seteando activeJourney directo")
                    confirmedHelpSeed = homeHelpSeed
                    homeHelpSeed = nil
                    activeJourney = journey
                    lastContactSheetJourney = journey
                    contactSheetJourney = journey
                } else {
                    dlog("🧳 [onJourneyCreated] path=switchToTrips — liveJourneys sigue en \(liveJourneys.count)")
                    router.openMyTrips()
                }
            }
        } else if route == "tripDetail", let journey = activeJourney {
            TripDetailView(
                route: routeStore.route,
                match: activeMatch,
                journey: journey,
                unreadCount: pendingReply ? 1 : 0
            )
            .environmentObject(routeStore)
        }
    }

    // MARK: – Assigned buddy card (paridad con AssignedBuddyCard de Android)



    /// La solicitud propia que sigue buscando buddy, para que el botón del Home
    /// diga "Buscando…". Con match ya no aplica: ese pedido dejó de buscar.
    ///
    /// Antes se leía de GET /matching/requests/:destino, que es la lista del
    /// BUDDY y excluye las solicitudes de quien pregunta: la propia nunca
    /// aparecía y el estado "Buscando" no se veía jamás.
    private func refreshOpenRequest(hasMatch: Bool) async {
        guard Session.hasSession, !hasMatch else {
            await MainActor.run { openRequest = nil }
            return
        }
        // Un fallo de red no borra lo que había: mejor seguir mostrando
        // "Buscando" un momento de más que esconder una búsqueda en curso.
        do {
            let mia = try await APIClient.shared.fetchMyRequest()
            let activa = (mia?.isActive == true) ? mia : nil
            await MainActor.run { openRequest = activa }
            dlog("🏠 [refreshOpenRequest] \(activa.map { "abierta cat=\($0.category)" } ?? "ninguna")")
        } catch {
            dlog("🏠 [refreshOpenRequest] falló (\(error.localizedDescription)) — conservo lo que había")
        }
    }

    /// Resuelve el GPS contra el backend y actualiza `resolvedLocation`.
    ///
    /// Separado de refreshHomeCommunityContext a propósito: antes la resolución
    /// vivía DENTRO de la rama "sin trip", después de un `return` temprano. Con
    /// un trip vivo nunca se ejecutaba, así que `resolvedLocation` se quedaba en
    /// nil para siempre y el Home no seguía al viajero: estando en Villa Rica
    /// con un trip a Chanchamayo, effectiveHomeContext no podía ver el GPS y
    /// caía a `liveJourneys.first` — Chanchamayo. Resolviendo ANTES de elegir
    /// rama, las reglas de effectiveHomeContext por fin reciben el dato que
    /// necesitan y aplican lo que siempre dijeron: GPS que no coincide con un
    /// trip → Ubicación actual.
    private func refreshResolvedLocation() async {
        guard let loc = locationService.userLocation else { return }

        // Throttle propio, porque refreshHomeCommunityContext se llama desde
        // muchos sitios (loadData, refreshTripState, journeyActivated, el
        // selector…), no solo desde el onChange del GPS. Al subir la
        // resolución fuera de la rama "sin trip" pasó a ejecutarse en todos
        // ellos: en un arranque se vieron cuatro POST /location/resolve con
        // las MISMAS coordenadas. Si no te has movido, la respuesta no puede
        // haber cambiado.
        let movido = lastResolveLocation.map { loc.distance(from: $0) } ?? .greatestFiniteMagnitude
        let edad   = Date().timeIntervalSince(lastResolveAt ?? .distantPast)
        if movido < Self.locationRefreshMeters, edad < 60, resolvedLocation != nil {
            dlog("🏠 [refreshResolvedLocation] sin cambios (\(Int(movido))m, \(Int(edad))s) — reutilizo \(resolvedLocation?.destinationName ?? "nil")")
            return
        }
        await MainActor.run {
            lastResolveLocation = loc
            lastResolveAt = Date()
        }

        let lat = loc.coordinate.latitude
        let lng = loc.coordinate.longitude

        do {
            let resolution = try await APIClient.shared.resolveLocation(lat: lat, lng: lng)
            await MainActor.run { applyResolvedLocation(resolution) }
        } catch is URLError {
            // Red caída ≠ "no estás en ningún sitio". Conservar la última
            // resolución: borrarla mandaba el Home a modo pioneer por un
            // túnel o un ascensor, y volvía con otro contenido al salir.
            dlog("🏠 [refreshResolvedLocation] ⚠️ red caída — conservo \(resolvedLocation?.destinationName ?? "nil")")
        } catch {
            // 204 sin match (el body vacío no decodifica) → fuera de cobertura.
            await MainActor.run { applyResolvedLocation(nil) }
        }
    }

    /// Aplica la resolución y avisa si el destino CAMBIÓ. El aviso es la mitad
    /// de la función: cuando el contenido se reemplaza sin decir por qué, se
    /// lee como un glitch — no como el Home siguiéndote.
    @MainActor
    private func applyResolvedLocation(_ resolution: APILocationResolution?) {
        let previousId   = resolvedLocation?.destinationId
        let previousName = resolvedLocation?.destinationName
        resolvedLocation = resolution
        // Velocidad: la guía del destino se baja ya, así abrir un lugar es inmediato.
        if let id = resolution?.destinationId, id != previousId { RouteStore.prefetch(destinationId: id) }

        guard let resolution else {
            if previousId != nil { dlog("🏠 [location] \(previousName ?? "?") → fuera de cobertura") }
            return
        }
        // Solo en el CAMBIO, no en la primera resolución: al abrir la app
        // "Ahora en Villa Rica" no es una novedad, es el estado inicial.
        guard let previousId, previousId != resolution.destinationId else { return }

        dlog("🏠 [location] \(previousName ?? "?") → \(resolution.destinationName)")
        locationChangeMessage = "Ahora en \(resolution.destinationName)"
        showLocationChangeToast = true
    }

    /// Recarga SOLO el carrusel de spots para la ubicación actual.
    ///
    /// loadData() completo trae journeys, matches, feed y destinos — demasiado
    /// para repetirlo cada vez que el viajero avanza unos cientos de metros.
    /// Los spots son lo único que depende de las coordenadas exactas.
    /// Reordena por cercanía los spots que ya están en pantalla, sin red.
    ///
    /// El backend ya los manda ordenados, pero para la posición que tenía el
    /// viajero cuando se pidieron. Caminando, ese orden envejece enseguida —
    /// los dos primeros están a 14 y 54 m. Con las coordenadas ya en el modelo,
    /// mantenerlo al día es una comparación local por fix.
    ///
    /// Sin animación cuando el orden no cambia: reasignar el array igualmente
    /// haría trabajo de diff a SwiftUI en cada tick del GPS.
    @MainActor
    private func resortSpots(from loc: CLLocation) {
        spotsStore.reorder(from: loc)
    }

    private func refreshSpotsForLocation() async {
        await SpotsStore.shared.refresh(lat: feedLat, lng: feedLng, reason: "gps", omitirSiReciente: true)
    }

    private func refreshHomeCommunityContext() async {
        // Resolver el GPS SIEMPRE y ANTES de elegir rama: effectiveTripJourney
        // se calcula a partir de effectiveHomeContext, que necesita saber si
        // hay ubicación resuelta para decidir. Consultarlo antes de resolver
        // era preguntar con la respuesta a medias.
        await refreshResolvedLocation()
        await MainActor.run { if !resolucionIntentada { resolucionIntentada = true } }

        // Si el contexto elegido es un trip, cargar el contexto de SU destino o
        // lugar (no necesariamente liveJourneys.first — puede ser cualquiera de
        // los trips vivos). Si el viajero eligió "Ubicación actual" (aunque haya
        // trip(s) vivo(s)), cae al branch de GPS de abajo — el contexto mostrado
        // siempre coincide con la ubicación que realmente se usará para el
        // Help Request.
        if let j = effectiveTripJourney {
            dlog("🏠 [refreshHomeCommunityContext] active trip — loading context")
            if let destId = j.destination?.id ?? j.destinationId,
               let ctx = try? await APIClient.shared.fetchPlaceContext(id: destId, source: "destination") {
                await MainActor.run { homeCommunityContext = ctx; homeBuddyCount = ctx.buddies }
                dlog("🏠 [refreshHomeCommunityContext] ✅ loaded from destination: buddies=\(ctx.buddies)")
            } else if let placeId = j.placeId,
                      let ctx = try? await APIClient.shared.fetchPlaceContext(id: placeId, source: "place") {
                await MainActor.run { homeCommunityContext = ctx; homeBuddyCount = ctx.buddies }
                dlog("🏠 [refreshHomeCommunityContext] ✅ loaded from place: buddies=\(ctx.buddies)")
            } else {
                await MainActor.run {
                    homeCommunityContext = APIPlaceContext(buddies: 0, totalBuddies: 0, stories: 0, status: "pioneer")
                    homeBuddyCount = 0
                }
                dlog("🏠 [refreshHomeCommunityContext] ❌ no context found — pioneer mode")
            }
            return
        }
        // Sin trip elegido — manda el destino que resolvió el backend arriba
        // (polígono → radio). Nunca la lista de 5 destacados: elegía el vecino
        // equivocado (ej: "Estás en La Merced" estando en Villa Rica).
        if let resolution = resolvedLocation {
            dlog("🏠 [refreshHomeCommunityContext] sin trip → \(resolution.destinationName) (\(resolution.matchedBy), \(resolution.distanceMeters)m)")
            // Con el destino resuelto ya se puede cargar "Comunidad viva"
            // aunque no exista trip (loadRecentHelp usa resolvedLocation).
            await loadRecentHelp()
    
            // Cargar contexto de la comunidad de este destino
            // Con el GPS del viajero: el conteo es de buddies que CUBREN este
            // punto (migración 018), no solo de los que tienen el destino en su
            // lista — por eso Breña decía 0 con buddies de Lima cubriendo la zona.
            if let ctx = try? await APIClient.shared.fetchPlaceContext(id: resolution.destinationId, source: "destination",
                                                                      lat: feedLat, lng: feedLng) {
                await MainActor.run { homeCommunityContext = ctx; homeBuddyCount = ctx.buddies }
                dlog("🏠 [refreshHomeCommunityContext] ✅ loaded context: buddies=\(ctx.buddies)")
                return
            }

            // Sin contexto: pioneer mode
            await MainActor.run {
                homeCommunityContext = APIPlaceContext(buddies: 0, totalBuddies: 0, stories: 0, status: "pioneer")
                homeBuddyCount = 0
            }
            dlog("🏠 [refreshHomeCommunityContext] → pioneer mode (0 buddies)")
        } else if locationService.userLocation != nil {
            // Hay GPS pero fuera de cobertura de todo destino conocido.
            await MainActor.run {
                homeCommunityContext = APIPlaceContext(buddies: 0, totalBuddies: 0, stories: 0, status: "pioneer")
                homeBuddyCount = 0
            }
            dlog("🏠 [refreshHomeCommunityContext] sin match de ubicación → pioneer mode")
        } else {
            dlog("🏠 [refreshHomeCommunityContext] no location — skipping")
        }
    }

    /// Card de un trip de Home — el match/badge dependen de si está activo.
    /// La actividad de la comunidad es la del DESTINO de este trip (cada lugar
    /// tiene su propia comunidad), no la del destino activo.
    @ViewBuilder
    private func tripCard(for journey: APIJourney) -> some View {
        let isActive = journey.status == "active"
        let destId = journey.destination?.id ?? journey.destinationId
        let help = destId.flatMap { recentHelpByDest[$0] } ?? []
        let helperName = help.first?.buddy?.fullName?.components(separatedBy: " ").first?.capitalized
        ActiveTripCard(
            journey: journey,
            match: isActive ? activeMatch : nil,
            pendingReply: pendingReply,
            statusText: isActive ? "EN CURSO" : "PRÓXIMO",
            recentHelperName: helperName,
            recentHelperTimeAgo: help.first.map { timeAgo($0.completedAt) },
            recentHelperAvatars: help.map { $0.buddy?.avatarUrl },
            recentHelperTotal: help.count,
            onContactBuddy: {
                if isActive {
                    dlog("🔵 [onContactBuddy] active — opening sheet journey=\(journey.id)")
                    lastContactSheetJourney = journey
                    contactSheetJourney = journey
                } else {
                    dlog("🔵 [onContactBuddy] pending — journey=\(journey.id) pendingJourney_before=\(pendingJourney?.id ?? "nil")")
                    pendingJourney = journey
                    showPendingContactSheet = true
                }
            },
            onOpenDetail: {
                if isActive { navPath.append("tripDetail") } else { navPath.append(journey) }
            }
        )
    }

    /// Revalida solo el estado del trip (activo/pendiente) — barato y frecuente.
    /// Cancela la llamada anterior si llegan múltiples disparos en ráfaga (post-creación de trip).
    private func refreshTripState(line: Int = #line) async {
        // Quién la pidió: al arrancar corre justo al terminar loadData y repite
        // journeys, matches, contexto y recent-help sin causa visible.
        let desdeCarga = Int(Date().timeIntervalSince(lastLoadDataAt ?? .distantPast))
        dlog("🔄 [refreshTripState] pedida — línea \(line) (última carga completa hace \(desdeCarga)s)")
        refreshStateTask?.cancel()
        let t = Task<Void, Never> { await _refreshTripStateBody() }
        refreshStateTask = t
        await t.value
    }

    private func _refreshTripStateBody() async {
        guard !isLoadingData else { dlog("🔄 [refreshTripState] loadData en vuelo — skip"); return }
        guard Session.hasSession else { dlog("🔄 [refreshTripState] sin sesión — skip"); return }
        guard !Task.isCancelled else { return }

        // Mark refresh time to throttle scenePhase changes
        await MainActor.run { lastRefreshTripStateAt = Date() }
        guard let journeys = try? await JourneysStore.shared.load(trigger: "inicio:refreshTripState") else {
            dlog("❌ [refreshTripState] fetchTravelerJourneys falló")
            return
        }
        dlog("🔄 [refreshTripState] \(journeys.count) journey(s): \(journeys.map { "\($0.destination?.name ?? "?"):\($0.status ?? "nil")" })")
        let active   = journeys.first(where: { $0.status == "active" })
        let planning = journeys.first(where: { $0.status == "planning" })

        // Recalcular el match activo — al cerrar un apoyo el match deja de estar
        // en estados activos, así el card vuelve a mostrar el ícono (no la foto).
        // Sin condicionar a `active`: desde el flujo conversacional el match
        // nace ANTES que el trip (el trip se crea al aceptar), así que exigir
        // trip primero dejaba al Home ciego justo en el caso nuevo.
        let matches = (try? await MatchingStore.shared.load(trigger: "inicio:refreshTripState")) ?? []
        let myId = Session.travelerId
        let resolvedMatch = matches.first(where: {
            ["accepted", "active", "pending"].contains($0.status) && $0.travelerId == myId
        })

        await MainActor.run {
            activeJourney  = active
            pendingJourney = planning
            activeMatch    = resolvedMatch
            liveJourneys   = journeys
                .filter { ["active", "planning"].contains($0.status) }
                .sorted { ($0.status == "active" ? 0 : 1) < ($1.status == "active" ? 0 : 1) }
            dlog("🔄 [refreshTripState] ✅ state written — activeJourney=\(active?.id.prefix(8) ?? "nil") liveJourneys=\(liveJourneys.count)")
        }
        // refreshHomeCommunityContext PRIMERO: resuelve resolvedLocation, del que
        // depende effectiveHomeContext — loadRecentHelp necesita ese valor fresco
        // para decidir si mostrar actividad local o caer al pulso global.
        await refreshHomeCommunityContext()
        await refreshOpenRequest(hasMatch: resolvedMatch != nil)
        await loadRecentHelp()
        await loadRecentHelpPerTrip()
        // Ruta en background — activos y planning la necesitan para el mapa
        if let active, !routeStore.isReady {
            let destId = active.destination?.id ?? active.destinationId
            await routeStore.fetchDestinationFromAPI(id: destId)
        } else if active == nil, let planning = journeys.first(where: { $0.status == "planning" }), !routeStore.isReady {
            let destId = planning.destination?.id ?? planning.destinationId
            await routeStore.fetchDestinationFromAPI(id: destId)
        }
    }

    /// Fetch ligero para navegar al detalle rápido tras "Ya llegué"
    private func quickLoadForDetail() async {
        guard Session.hasSession else { return }
        guard let journeys = try? await APIClient.shared.fetchTravelerJourneys() else { return }
        let active = journeys.first(where: { $0.status == "active" })

        // Asegura que routeStore tenga la ruta
        if let active, !routeStore.isReady {
            let destId = active.destination?.id ?? active.destinationId
            await routeStore.fetchDestinationFromAPI(id: destId)
        }

        // Cargar match si hay viaje activo
        if let active {
            let matches = try? await MatchingStore.shared.load(trigger: "inicio:quickLoadForDetail")
            let all = matches ?? []
            let myId2 = Session.travelerId
            let found = all.first(where: { ["accepted", "active", "pending"].contains($0.status) && $0.travelerId == myId2 })
            await MainActor.run {
                activeJourney = active
                activeMatch = found
            }
        }

        // Navegar cuando routeStore esté listo (onChange lo maneja si aún no está)
        if routeStore.isReady, active != nil {
            await MainActor.run {
                guard pendingNavToDetail else { return }
                pendingNavToDetail = false
                router.switchTo(.inicio)
                navPath.append("tripDetail")
            }
        }
    }

    private func activateNextTrip() async {
        guard !isActivatingNextTrip else { return }
        guard let current = activeJourney, let next = pendingJourney else { return }
        isActivatingNextTrip = true
        defer { isActivatingNextTrip = false }
        do {
            // 1. Cancel active buddy match
            if let match = activeMatch {
                do {
                    _ = try await APIClient.shared.updateMatchStatus(matchId: match.id, status: "cancelled")
                } catch {
                    dlog("⚠️ [activateNextTrip] updateMatchStatus(cancelled) falló: \(error)")
                }
            }
            // 2. Complete current trip
            try await APIClient.shared.updateJourneyStatus(journeyId: current.id, status: "completed")
            // 3. Activate next trip
            try await APIClient.shared.updateJourneyStatus(journeyId: next.id, status: "active")
            // 4. Refresh
            await loadData()
        } catch {
            dlog("❌ [activateNextTrip] \(error)")
        }
    }

    /// Una carga completa del Home a la vez. Dos disparos seguidos (p. ej. al
    /// volver de una pantalla y una notificación casi a la vez) hacían dos
    /// rondas enteras de journeys, matches, mensajes, ofertas, historias y
    /// spots. Si hay una en vuelo o terminó hace menos de 5 s, se ignora; los
    /// gestos explícitos del usuario (pull to refresh, reintentar, tocar el
    /// tab) pasan `force: true`.
    private func loadData(force: Bool = false, reason: String = "", line: Int = #line) async {
        // Quién la pidió: sin esto no se sabe qué disparó una segunda carga
        // completa (la de las 20:29:13 no tenía causa visible en los logs).
        let origen = reason.isEmpty ? "línea \(line)" : "\(reason), línea \(line)"
        dlog("🏠 [loadData] pedida — \(origen)\(force ? " (force)" : "")")
        // Coalescing, no solo debounce: si ya hay una carga en vuelo, un
        // segundo toque (aunque sea force) no debe abrir una segunda
        // pipeline completa. cancel() en un Task de Swift solo marca
        // isCancelled — _loadDataBody no lo revisa en cada await, así que
        // "cancelar y relanzar" terminaba corriendo ambas hasta el final
        // (3 toques rápidos en el tab = 3 loadData completos en paralelo).
        // Se deja seguir la carga en vuelo; el tap no se pierde, sale
        // servido por esa misma carga cuando termine.
        if loadDataTask != nil {
            dlog("🏠 [loadData] \(reason.isEmpty ? "" : "(\(reason)) ")ignorado — ya hay una carga en vuelo")
            return
        }
        let edad = Date().timeIntervalSince(lastLoadDataAt ?? .distantPast)
        if !force, edad < 5 {
            dlog("🏠 [loadData] \(reason.isEmpty ? "" : "(\(reason)) ")ignorado — última hace \(Int(edad))s")
            return
        }
        let task = Task<Void, Never> { [self] in await _loadDataBody(force: force) }
        loadDataTask = task
        await task.value
        if loadDataTask == task {
            loadDataTask = nil
            lastLoadDataAt = Date()
        }
    }

    /// Quita el esqueleto una sola vez y deja constancia de cuándo.
    @MainActor
    private func terminarEsqueleto(motivo: String = "viajes resueltos") {
        guard isLoadingData else { return }
        dlog("⏱️ [tiempo] Home listo (fuera el esqueleto) a los \(Cronometro.desdeArranque())ms del arranque, con \(spotsStore.spots.count) spot(s) en memoria — \(motivo)")
        isLoadingData = false
        PerfLog.ms("inicio-listo(\(motivo))", since: Cronometro.arranque)
        let listo = Cronometro.desdeArranque()
        if listo < 60_000 { Telemetry.track(.screenLoaded(.inicio, ms: listo, fromCache: false)) }
    }

    private func _loadDataBody(force: Bool) async {
        guard !Task.isCancelled else { return }
        let t0 = Date()
        defer { dlog("⏱️ [tiempo] loadData completo \(Cronometro.ms(desde: t0))ms (desde el arranque \(Cronometro.desdeArranque())ms)") }
        await pintarDesdeCache()
        await cargarContenidoPublico()

        // Sin ninguna sesión (ni guest ni verified): solo contenido público.
        let tid = Session.travelerId
        dlog("🏠 [loadData] hasSession=\(Session.hasSession) travelerId=\(tid?.prefix(8) ?? "nil") isVerified=\(Session.isVerified)")
        guard Session.hasSession else {
            dlog("🏠 [loadData] sin sesión — solo contenido público")
            await MainActor.run {
            terminarEsqueleto()
        }
            await refreshHomeCommunityContext()
                return
        }
        guard await cargarContenidoPrivado(force: force) else { return }
        await terminarCarga()
    }

    /// Pista inicial + cache: dibuja el Home sin esperar la red cuando se puede.
    private func pintarDesdeCache() async {
        await MainActor.run {
            loadDataFailed = false
            // Pista "general" y spots en cache: el Home se dibuja ya, sin
            // esperar los viajes. Con la pista "viaje" (o sin pista) se espera
            // como siempre: dibujar esa rama pediría datos del viaje guardados,
            // y la pista no los guarda a propósito.
            if pistaInicial == .general, !spotsStore.spots.isEmpty {
                terminarEsqueleto(motivo: "pista general")
            } else if pistaInicial == .viaje, !spotsStore.spots.isEmpty,
                      let previos = JourneysStore.shared.desdeDisco() {
                // Pista "viaje" con los journeys de la última sesión en disco:
                // se dibuja YA con eso y la red lo confirma después (el bloque
                // de más abajo reescribe el estado con la respuesta real).
                // Sin esto el Home esperaba ~4 s la respuesta de /journeys
                // para saber qué rama pintar.
                let vivos = previos
                    .filter { ["active", "planning"].contains($0.status) }
                    .sorted { ($0.status == "active" ? 0 : 1) < ($1.status == "active" ? 0 : 1) }
                if !vivos.isEmpty {
                    if contactSheetJourney == nil {
                        activeJourney = previos.first(where: { $0.status == "active" })
                    }
                    pendingJourney = previos.first(where: { $0.status == "planning" })
                    liveJourneys   = vivos
                    viajesConfirmados = true
                    terminarEsqueleto(motivo: "journeys en cache de disco (\(vivos.count))")
                }
            }
        }
    }

    /// Spots, bootstrap y destinos: lo público, que carga con o sin sesión.
    private func cargarContenidoPublico() async {
        // ── Contenido PÚBLICO: siempre carga, sin importar la sesión ──
        // exploreCards va en paralelo con destinations, ANTES de que
        // isLoadingData pase a false — si se carga después (como antes),
        // el composer alcanza a pintar la grilla de categorías vacía de
        // fotos y recién after eso salta al carrusel, un flash visible.
        // Spots: sin esperar y sin reemplazar. La lista en pantalla sale del
        // cache de SpotsStore, así que no hay que retener isLoadingData por
        // ella; y si esta petición falla, la lista buena se conserva.
        //
        // Con permiso de ubicación pero todavía sin fix, no se pide aquí: el
        // primer fix lo hará con coordenadas. Pedirla ahora sin coordenadas y
        // otra vez un segundo después era la petición duplicada del arranque.
        let authorized = locationService.authorizationStatus == .authorizedWhenInUse ||
                         locationService.authorizationStatus == .authorizedAlways
        // Sin fix todavía, la ubicación que el sistema ya conoce (si es de los
        // últimos 10 minutos) alcanza para pedir: esperar el fix nuevo solo
        // retrasaba la petición. Cuando el fix llega, el reorden local lo
        // aplica y la red solo se repite si de verdad cambió el lugar.
        let conocida = authorized && feedLat == nil
            ? locationService.ubicacionConocida(maxEdad: 600) : nil
        let spotsLat = feedLat ?? conocida?.coordinate.latitude
        let spotsLng = feedLng ?? conocida?.coordinate.longitude
        // Un solo viaje de red para journeys, matches, destinos, feed y ayudas
        // cercanas. Vuelve al instante; las peticiones normales de más abajo
        // esperan ese viaje y se sirven de él (ver HomeBootstrap).
        await HomeBootstrap.shared.preparar(lat: spotsLat, lng: spotsLng)
        if spotsLat != nil || !authorized {
            if conocida != nil { dlog("🗂️ [spots] loadData: pido con la ubicación conocida, sin esperar el fix") }
            Task { await SpotsStore.shared.refresh(lat: spotsLat, lng: spotsLng, reason: "loadData") }
        } else {
            dlog("🗂️ [spots] loadData: esperando el primer fix del GPS para pedir con coordenadas")
        }

        // Los destinos no deciden nada de lo que se ve en el Home (solo se
        // guardan y se precargan sus portadas), así que no retienen el
        // esqueleto: cargan por su cuenta.
        Task {
            let tDest = Date()
            let fetchedDests = (try? await APIClient.shared.fetchDestinations()) ?? []
            dlog("⏱️ [tiempo] destinations \(Cronometro.ms(desde: tDest))ms → \(fetchedDests.count)")
            await MainActor.run {
                destinations = fetchedDests
                ImagePrefetcher.prefetch(destinations.compactMap { $0.coverUrl })
            }
        }
    }

    /// Journeys, ruta, matches y chat del viajero con sesión.
    /// Devuelve false cuando la carga debe cortarse ahí (cancelada o cambió la
    /// identidad a mitad de camino), igual que los `return` de antes.
    private func cargarContenidoPrivado(force: Bool) async -> Bool {
        // ── Contenido PRIVADO: guest y verified cargan sus journeys ──

        do {
            // fetchTravelerJourneys usa el JWT (traveler o Supabase) — válido para ambos.
            let snapshotId = Session.travelerId   // capturar ANTES del await
            dlog("🏠 [loadData] fetching journeys para travelerId=\(snapshotId?.prefix(8) ?? "nil")…")
            let store = JourneysStore.shared
            let journeys: [APIJourney]
            if force {
                journeys = try await store.refresh(trigger: "inicio:loadData")
            } else {
                journeys = try await store.load(trigger: "inicio:loadData")
            }
            guard !Task.isCancelled else { return false }
            dlog("🏠 [loadData] \(journeys.count) journey(s) recibidos: \(journeys.map { "\($0.destination?.name ?? "?"):\($0.status ?? "nil")" })")
            // Anti cross-account guard: if identity was hydrated mid-flight (cold launch
            // where validate() forces a refresh after loadData already started with nil),
            // discard the stale response and retry immediately with the correct identity.
            guard Session.travelerId == snapshotId else {
                let newId = Session.travelerId?.prefix(8) ?? "?"
                dlog("⚠️ [loadData] travelerId cambió (nil → \(newId)) — descarto y reintento con identidad correcta")
                await MainActor.run {
            terminarEsqueleto()
        }
                Task { await loadData() }
                return false
            }
            let active   = journeys.first(where: { $0.status == "active" })
            let planning = journeys.first(where: { $0.status == "planning" })
            dlog("🏠 [loadData] active=\(active?.id.prefix(8) ?? "nil") planning=\(planning?.id.prefix(8) ?? "nil")")

            if let active, !routeStore.isReady {
                let destId = active.destination?.id ?? active.destinationId
                await routeStore.fetchDestinationFromAPI(id: destId)
            } else if active == nil, let planning, !routeStore.isReady {
                let destId = planning.destination?.id ?? planning.destinationId
                await routeStore.fetchDestinationFromAPI(id: destId)
            }

            // Calcular nuevo estado antes de escribir al MainActor.
            let newLive = journeys
                .filter { ["active", "planning"].contains($0.status) }
                .sorted { ($0.status == "active" ? 0 : 1) < ($1.status == "active" ? 0 : 1) }
            await MainActor.run {
                // No pisamos activeJourney si el contact sheet está abierto —
                // onDismiss hace el update optimista y refreshTripState confirma.
                if contactSheetJourney == nil {
                    activeJourney = active
                }
                pendingJourney = planning
                liveJourneys   = newLive
                dlog("🏠 [loadData] ✅ state written — activeJourney=\(active?.id.prefix(8) ?? "nil") liveJourneys=\(newLive.count)")
                viajesConfirmados = true
                // Con los viajes resueltos el Home ya sabe qué rama dibujar
                // (con viaje o sin viaje), y el feed sale de los spots en
                // cache. Esperar los matches y el chat —o los destinos— solo
                // retenía un feed que ya estaba listo. Antes de esto NO: si la
                // rama cambiara después, el feed se rehace y la tarjeta a la
                // vista cambia.
                terminarEsqueleto()
            }

            let shouldFetchMatch = await MainActor.run { activeJourney != nil }
            if shouldFetchMatch {
                let matches = try await MatchingStore.shared.load(trigger: "inicio:loadData")
                guard !Task.isCancelled else { return false }
                dlog("🏠 [loadData] \(matches.count) match(es): \(matches.map { "\($0.status ?? "?")" })")
                // Must filter by travelerId: user may simultaneously be a buddy for
                // another traveler, and fetchMatches() returns matches in both roles.
                // Without this guard, the buddy-role match can win the .first() and
                // the home shows the user's own name in the "Hablar con tu buddy" card.
                let myId = Session.travelerId
                let found = matches.first(where: {
                    ["accepted", "active", "pending"].contains($0.status) && $0.travelerId == myId
                })
                await MainActor.run { activeMatch = found }
                await chatStore.load(prefetched: matches)
            }
        } catch {
            // Una carga CANCELADA no es un fallo: pasa cada vez que una carga
            // nueva (arrastrar para refrescar, volver de una pantalla) reemplaza
            // a la que estaba en curso. Marcarla como fallo mostraba "No pudimos
            // cargar" justo cuando la carga nueva ya estaba trayendo los datos.
            let cancelada = error is CancellationError
                || (error as? URLError)?.code == .cancelled
                || Task.isCancelled
            if cancelada {
                dlog("🏠 [loadData] cancelada por una carga más nueva — no es un error")
            } else {
                dlog("❌ [loadData] ERROR: \(error)")
                await MainActor.run { loadDataFailed = true }
            }
        }
        return true
    }

    /// Cierre: quita el esqueleto, navega si venía de «Ya llegué» y refresca Comunidad.
    private func terminarCarga() async {
        await MainActor.run {
            terminarEsqueleto()
        }
        let doneJourney = await MainActor.run { activeJourney?.id.prefix(8) ?? "nil" }
        let doneLive = await MainActor.run { liveJourneys.count }
        dlog("🏠 [loadData] done — activeJourney=\(doneJourney) liveJourneys=\(doneLive)")

        // Si viene de "Ya llegué", navegar directo al mapa
        await MainActor.run {
            if pendingNavToDetail, activeJourney != nil, routeStore.isReady {
                pendingNavToDetail = false
                navPath.append("tripDetail")
            }
        }

        // "Historias de viajeros" vive ahora en el tab Trips
        // (TravelerStoriesSection): el Home ya no pide el feed.

        // Buddies cerca para el composer de la Home + resolvedLocation fresco.
        // PRIMERO: loadRecentHelp depende de effectiveHomeContext, que a su vez
        // depende de resolvedLocation — sin este orden, Comunidad Viva podía
        // mostrar la actividad del trip aunque el selector ya mostrara
        // "Ubicación actual" (un ciclo de refresh atrasado).
        await refreshHomeCommunityContext()
        // Sin force: refreshHomeCommunityContext ya la pidió un instante antes
        // cuando no hay trip, y con force salía una segunda recent-help-nearby
        // idéntica en cada carga. El throttle de 30 s deduplica; con trip
        // elegido (que no pasa por ahí) la petición sigue saliendo aquí.
        await loadRecentHelp()
        await loadRecentHelpPerTrip()
        // Comunidad viva es global — no depende de trip ni de GPS resuelto,
        // así que se carga siempre acá, sin importar en qué rama cayó
        // refreshHomeCommunityContext arriba.
    }

    /// Sin ubicación o lejos de Villa Rica (Keyla, 29 Nov 2026): Inicio pide los
    /// lugares alrededor del centro de Villa Rica.
    private var feedOrigin: CLLocation {
        // Con permiso y sin fix todavía: la ubicación reciente que el sistema ya conoce.
        if let u = locationService.userLocation ?? locationService.ubicacionConocida(maxEdad: 600), u.distance(from: HomeRowsView.villaRicaCenter) <= Double(HomeRowsView.localRadiusMeters) { return u }
        return HomeRowsView.villaRicaCenter
    }
    private var feedLat: Double? { feedOrigin.coordinate.latitude }
    private var feedLng: Double? { feedOrigin.coordinate.longitude }


    private func activatePendingJourney(_ journey: APIJourney) async {
        do {
            try await APIClient.shared.updateJourneyStatus(journeyId: journey.id, status: "active")
        } catch {
            dlog("⚠️ [activatePendingJourney] updateJourneyStatus(active) falló: \(error)")
        }
        await MainActor.run {
            pendingJourney = nil
            activeJourney = journey
            NotificationCenter.default.post(name: .journeyActivated, object: nil)
        }
        await loadData()
    }

    private var dateLabel: String {
        BuddyFormat.weekdayDotDayDeMonth.string(from: Date()).uppercased()
    }

    // MARK: Comunidad viva — ayudas recién terminadas en tu destino
    /// - Parameter force: ignora el throttle (para pull-to-refresh / eventos reales)
    private func loadRecentHelp(force: Bool = false) async {
        // Regla de Comunidad viva: la actividad local SOLO aplica cuando el
        // contexto EFECTIVO es un trip — y del TRIP ELEGIDO, no necesariamente
        // activeJourney/pendingJourney (con 2+ trips vivos puede ser cualquiera).
        // Con "Ubicación actual" (el default cuando GPS y trip no coinciden —
        // ver effectiveHomeContext), mostrar la actividad de un trip que ni
        // siquiera es el que se está usando ahora mismo confunde: recentHelp
        // queda vacío y la sección cae al pulso global (loadCommunityPulseIfNeeded).
        // La ubicación manda: con GPS, las ayudas de CERCA del viajero, sean del
        // destino que sean. Sin GPS, el destino del trip como antes.
        let geoKey: String? = feedLat.flatMap { la in feedLng.map { String(format: "geo:%.2f,%.2f", la, $0) } }
        guard let destId = geoKey ?? (effectiveTripJourney.flatMap { $0.destination?.id ?? $0.destinationId }) else {
            recentHelp = []; recentHelpDestId = nil; return
        }

        // Anti re-entrada: una sola petición en vuelo a la vez
        if isLoadingRecentHelp { return }

        // Throttle: no refetchar el mismo destino en < 30 s (salvo force).
        // Esto corta el loop de llamadas idénticas disparadas por re-renders.
        if !force,
           recentHelpDestId == destId,
           let at = recentHelpLoadedAt,
           Date().timeIntervalSince(at) < 30 {
            return
        }

        isLoadingRecentHelp = true
        defer { isLoadingRecentHelp = false }
        do {
            let result: [APIRecentHelp]
            if geoKey != nil, let la = feedLat, let lo = feedLng {
                result = try await APIClient.shared.fetchRecentHelpNearby(lat: la, lng: lo)
            } else {
                result = try await APIClient.shared.fetchRecentHelp(destinationId: destId)
            }
            // Solo actualiza si el destino sigue siendo el mismo (anti carrera con
            // cambios de trip) y conserva lo último conocido si llega vacío por un
            // blip — la prueba social no debe parpadear al refrescar.
            if !result.isEmpty || recentHelpDestId != destId {
                recentHelp = result
            }
            recentHelpDestId = destId
            recentHelpLoadedAt = Date()
        } catch {
            // Error transitorio (p. ej. al hacer pull-to-refresh): preserva la
            // info actual en vez de borrarla.
        }
    }

    /// Carga la actividad de comunidad de CADA destino vivo (uno por trip del
    /// carrusel), en paralelo. Así cada card muestra su propia prueba social.
    private func loadRecentHelpPerTrip() async {
        let destIds = Set(liveJourneys.compactMap { $0.destination?.id ?? $0.destinationId })
        await withTaskGroup(of: (String, [APIRecentHelp]).self) { group in
            for id in destIds {
                group.addTask {
                    let r = (try? await APIClient.shared.fetchRecentHelp(destinationId: id)) ?? []
                    return (id, r)
                }
            }
            var collected: [String: [APIRecentHelp]] = [:]
            for await (id, r) in group { collected[id] = r }
            await MainActor.run {
                // Conserva lo previo si algo llega vacío por un blip (no parpadear)
                for (id, r) in collected where !r.isEmpty || recentHelpByDest[id] == nil {
                    recentHelpByDest[id] = r
                }
            }
        }
    }

    private func timeAgo(_ date: Date?) -> String {
        BuddyFormat.timeAgo(date)
    }
}

// MARK: – TRIP DETAIL GATE
// El mapa necesita la ruta cargada; esta puerta la obtiene al entrar
// (única parte del flujo que depende de la ubicación).

struct TripDetailGate: View {
    let journey: APIJourney
    var match: APIMatch? = nil
    var unreadCount: Int = 0
    @EnvironmentObject var routeStore: RouteStore
    @State private var mapState: MapLoadState = .loading

    var body: some View {
        Group {
            switch mapState {
            case .loading:
                ZStack {
                    Color.canvas.ignoresSafeArea()
                    ProgressView().tint(Color.inkMuted)
                }

            case .guideAvailable:
                TripDetailView(route: routeStore.route, match: match,
                               journey: journey, unreadCount: unreadCount)
                    .environmentObject(routeStore)

            case .noGuide(let lat, let lng):
                // Sin guía curada pero tenemos coords: usar TripDetailView con places:[]
                // para mostrar el mapa centrado + el estado "Sin explorar aún" del sheet.
                let emptyRoute = Route(
                    id: UUID(),
                    title: journey.destination?.name ?? journey.place?.name ?? "Tu destino",
                    subtitle: journey.destination?.city ?? "",
                    city: journey.destination?.city ?? "",
                    places: [],
                    centerLat: lat,
                    centerLng: lng
                )
                TripDetailView(route: emptyRoute, match: match,
                               journey: journey, unreadCount: unreadCount)
                    .environmentObject(routeStore)

            case .noData:
                NoGuideMapView(
                    name: journey.destination?.name ?? journey.place?.name ?? "Tu destino",
                    lat: nil, lng: nil
                )

            case .error:
                VStack(spacing: Spacing.md) {
                    Image(systemName: "map")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(Color.inkMuted)
                    Text("No pudimos cargar la ruta")
                        .font(BT.callout)
                        .foregroundStyle(Color.inkMuted)
                    Button {
                        mapState = .loading
                        Task { mapState = await routeStore.ensureLoaded(for: journey) }
                    } label: {
                        Text("Reintentar")
                            .font(BT.footnoteBold)
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, Spacing.lg)
                            .padding(.vertical, 10)
                            .background(Color.surface)
                            .clipShape(Capsule())
                            .overlay(Capsule().strokeBorder(Color.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.canvas)
            }
        }
        .task {
            let state = await routeStore.ensureLoaded(for: journey)
            dlog("🗺️ [TripDetailGate] journey=\(journey.id.prefix(8)) dest=\(journey.destination?.name ?? "nil") placeId=\(journey.placeId ?? "nil") → mapState=\(state)")
            mapState = state
        }
    }
}

// Vista para viajes GPS sin guía curada: mapa centrado o mensaje informativo.
// Vista para viajes GPS sin guía curada: mapa real con pin, o mensaje si no hay coords.
private struct NoGuideMapView: View {
    let name: String
    let lat: Double?
    let lng: Double?

    var body: some View {
        if let lat, let lng {
            MapPinView(name: name, lat: lat, lng: lng)
        } else {
            VStack(spacing: Spacing.md) {
                LocationPin(size: 46)
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(Color.brand)
                Text(name)
                    .font(BT.title3)
                    .foregroundStyle(Color.ink)
                Text("Aún no tenemos una guía para este destino.")
                    .font(BT.callout)
                    .foregroundStyle(Color.inkMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Spacing.lg)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.canvas)
        }
    }
}

import MapKit

private struct MapPinView: View {
    let name: String
    let lat: Double
    let lng: Double

    @State private var region: MKCoordinateRegion

    /// span por defecto (0.05) = nivel destino, usado por los llamados existentes.
    /// El mapa de un spot concreto pasa uno mucho más chico para hacer zoom ahí.
    init(name: String, lat: Double, lng: Double, span: Double = 0.05) {
        self.name = name
        self.lat  = lat
        self.lng  = lng
        _region = State(initialValue: MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: lat, longitude: lng),
            span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)
        ))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            BuddyMap(
                camera: Binding(get: { .region(region) }, set: { if let r = $0.region { region = r } }),
                pins: [.marker(id: "destino", coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng), label: name)]
            )
            .ignoresSafeArea(edges: .top)

            // Chip con el nombre del destino sobre el mapa
            HStack(spacing: Spacing.xs) {
                LocationPin(size: 16)
                    .foregroundStyle(Color.brand)
                Text(name)
                    .font(BT.footnoteBold)
                    .foregroundStyle(Color.ink)
            }
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, 10)
            .background(.thinMaterial, in: Capsule())
            .padding(.bottom, Spacing.xl)
        }
    }
}

// MARK: – ACTIVE VISIT CARD
// Calm teal gradient. Editorial typography. No gaming badges.

// MARK: – REGISTER CTA CARD

// MARK: – FIND A BUDDY PRIMARY CTA
// Tarjeta principal de la home: pedir ayuda en un toque. El Trip se crea o
// reusa automáticamente — el usuario nunca ve una pantalla de "crear trip".

// Selector explícito de contexto Home: "Ubicación actual" vs "Mi viaje".
/// Una fila seleccionable del dropdown: un trip vivo (journey.id + nombre a mostrar).
// Carries both pieces the home-help sheet needs atomically.
// Using this as the .sheet(item:) driver eliminates the Bool/optional
// desync that caused blank screens on first open.
/// El destino completo como ruta de navegación. APIJourney no sirve —puede no
/// haber trip— y APIPlaceCard tampoco: eso es un spot, no la ciudad.
struct DestinationMapRoute: Hashable {
    let destinationId: String
    let name: String
}

/// Perfil de otro viajero, abierto a pantalla completa (push), no en hoja.
struct TravelerProfileRoute: Hashable {
    let travelerId: String
    let name: String?
    let avatarUrl: String?
}

struct HomeHelpItem: Identifiable {
    let id = UUID()
    let destinationId: String
    let seed: (category: String, description: String?)?
    var journey: APIJourney? = nil
    /// El CTA del carrusel abre la conversación directamente (sin categoría
    /// todavía); el resto de entradas siguen cayendo en el selector clásico.
    var startsConversation: Bool = false
}

// MARK: – DESTINATION THUMB CARD
// Photo card matching design reference: rounded rect photo + name below

// MARK: – PUBLISHED TRIP CARD

// MARK: – TRIP STORY CARD (álbum de viaje)
// La unidad es un trip finalizado, presentado como ÁLBUM. Carrusel estilo IG:
// cada momento se ve COMPLETO (sin recortar) y se desliza ←/→.

/// Identifica al buddy de una fila del pulso para presentar su perfil.
struct PulseProfileTarget: Identifiable {
    let id: String
    let name: String?
    let avatarUrl: String?
}

struct PublishedTripCard: View {
    let journey: APIJourney
    var featured: Bool = false
    var matchesMyDestination: Bool = false
    var nearby: Bool = false
    /// La lista donde está la tarjeta: el visor sigue con la siguiente al deslizar.
    var siblings: [APIJourney] = []

    @State private var showStory = false
    @State private var page = 0

    private var destName: String {
        TripPlaceLine.make(destination: journey.destination?.name ?? journey.place?.name ?? journey.title ?? "Mi viaje",
                           spots: journey.spotNames ?? [])
    }
    private var authorName: String { (journey.users?.fullName ?? "Buddy").capitalized }
    private var thumbs: [String] {
        let raw = journey.pageThumbs ?? []
        // Sin log aquí: esta propiedad se lee varias veces en cada render
        // (conteo, páginas, indicador…) y el print por lectura era el "5 veces
        // por card" de los logs. Se loguea una vez, al aparecer la card.
        return raw.filter { !$0.isEmpty }
    }
    private var durationLine: String? {
        guard let d = journey.durationDays else { return nil }
        return "en \(d) \(d == 1 ? "día" : "días")"
    }

    // Aspect ratio of the memoir canvas (height ÷ width).
    // Derived once from CanvasViewModel.pageSize — a process-level constant that
    // represents the memoir page format, not a runtime window dimension.
    // Using the ratio (not the absolute values) means the carousel height is always
    // derived from the actual container width at layout time via aspectRatio(_:).
    private let memoirRatio: CGFloat =
        CanvasViewModel.pageSize.height / max(1, CanvasViewModel.pageSize.width)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            carousel
            footer
        }
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
        .cardShadow()
        .padding(.horizontal, Spacing.edge)
        .fullScreenCover(isPresented: $showStory) { StoryViewerSheet(journeys: siblings, start: journey) }

        .onAppear { dlog("🖼️ [StoryCard] aparece id=\(journey.id.prefix(8)) fotos=\(thumbs.count)") }
    }

    // Height is derived from the actual container width via aspectRatio — zero
    // dependency on UIScreen.main.bounds. GeometryReader in the overlay reads the
    // already-resolved frame so content receives exact pixel-perfect dimensions.
    private var carousel: some View {
        Color.clear
            .aspectRatio(1 / memoirRatio, contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    ZStack {
                        carouselMedia(width: geo.size.width, height: geo.size.height)
                        VStack(spacing: 0) {
                            // Scrim: garantiza legibilidad en fotos claras
                            LinearGradient(
                                colors: [.black.opacity(0.38), .clear],
                                startPoint: .top, endPoint: .bottom
                            )
                            .frame(height: 64)
                            Spacer()
                        }
                        VStack(spacing: 0) {
                            HStack {
                                // El destino abre el MISMO mapa que Inicio, empujado en
                                // la navegación del tab (Keyla, 19 Nov 2026: reusar
                                // componentes). El resto de la foto abre la historia.
                                NavigationLink(value: DestinationMapRoute(
                                    destinationId: journey.destination?.id ?? journey.destinationId ?? "",
                                    name: destName)) {
                                    HStack(spacing: 4) {
                                        Text(destName)
                                            .font(BT.footnoteBold)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10, weight: .bold))
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(.black.opacity(0.25), in: Capsule())
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(journey.destination?.id == nil && journey.destinationId == nil)
                                .accessibilityLabel("Ver el mapa de \(destName)")
                                .padding(.horizontal, 10)
                                .padding(.top, 4)
                                Spacer()
                            }
                            Spacer()
                            if thumbs.count > 1 { pageIndicator }
                        }
                    }
                    // Pin ZStack to the resolved frame so it cannot report a larger
                    // layout size back up the tree (guards against any future child
                    // view that might over-expand).
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                }
            }
            .background(Color(white: 0.96))
            .clipped()
    }

    @ViewBuilder
    private func carouselMedia(width w: CGFloat, height h: CGFloat) -> some View {
        let _ = dlog("🎠 [carouselMedia] id=\(journey.id.prefix(8)) thumbs=\(thumbs.count) coverUrl=\(journey.destination?.coverUrl ?? "nil")")
        if thumbs.isEmpty {
            // No memoir pages: show destination cover with scaledToFill.
            CachedImage(urlString: journey.destination?.coverUrl) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                LinearGradient(colors: [Color.tealDeep, Color.teal],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .frame(width: w, height: h)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture { Haptic.light(); showStory = true }

        } else if thumbs.count == 1 {
            // Single memoir page: plain CachedImage — no TabView, no UIPageViewController,
            // no horizontal UIScrollView in the hierarchy → eliminates the overflow vector.
            fittedMemoirPage(url: thumbs[0], width: w, height: h)
                .contentShape(Rectangle())
                .onTapGesture { Haptic.light(); showStory = true }

        } else {
            // Multiple memoir pages: TabView with fully pinned width × height so the
            // UIPageViewController never reports an ambiguous contentSize to the ancestor
            // UIScrollView (which is the root cause of the horizontal layout corruption).
            TabView(selection: $page) {
                ForEach(Array(thumbs.enumerated()), id: \.offset) { i, url in
                    fittedMemoirPage(url: url, width: w, height: h)
                        .contentShape(Rectangle())
                        .onTapGesture { Haptic.light(); showStory = true }
                        .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(width: w, height: h)
        }
    }

    /// Una página de memoir cuyo aspect ratio no coincide con el de la card
    /// (p. ej. una foto apaisada) deja franjas vacías arriba/abajo con
    /// `scaledToFit`. En vez de mostrarlas en gris plano, se rellenan con la
    /// misma foto agrandada y desenfocada detrás — la foto sigue completa,
    /// sin recortar, pero ya no se ve como un borde roto.
    @ViewBuilder
    private func fittedMemoirPage(url: String, width w: CGFloat, height h: CGFloat) -> some View {
        ZStack {
            CachedImage(urlString: url) { img in
                img.resizable().scaledToFill()
            } placeholder: { Color(white: 0.96) }
            .frame(width: w, height: h)
            .clipped()
            .blur(radius: 30)
            .overlay(Color.black.opacity(0.15))

            CachedImage(urlString: url) { img in
                img.resizable().scaledToFit()
            } placeholder: { Color.clear }
            .frame(width: w, height: h)
        }
        .frame(width: w, height: h)
        .clipped()
    }

    private var pageIndicator: some View {
        HStack(spacing: 6) {
            ForEach(0..<thumbs.count, id: \.self) { i in
                Circle()
                    .fill(i == page ? Color.white : Color.white.opacity(0.5))
                    .frame(width: 6, height: 6)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: page)
        .padding(.vertical, 6).padding(.horizontal, 10)
        .background(Capsule().fill(.black.opacity(0.28)))
        .padding(.bottom, 10)
    }

    // Pie minimalista: solo viajero + duración (sin destino ni "Ver álbum")
    private var footer: some View {
        HStack(spacing: 8) {
            authorRow
            Spacer(minLength: 4)
            if let d = durationLine {
                Text(d).font(BT.subhead).foregroundStyle(Color.inkMuted)
            }
        }
        .padding(14)
        .contentShape(Rectangle())
        .onTapGesture { Haptic.light(); showStory = true }
    }

    /// Avatar + nombre. Con id de autor abre su perfil; sin id se comporta
    /// como el resto del pie y abre la historia.
    @ViewBuilder
    private var authorRow: some View {
        if let id = journey.users?.id {
            NavigationLink(value: TravelerProfileRoute(travelerId: id,
                                                       name: journey.users?.fullName,
                                                       avatarUrl: journey.users?.avatarUrl)) {
                authorLabel
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture().onEnded { Haptic.light() })
        } else {
            authorLabel
                .contentShape(Rectangle())
                .onTapGesture { Haptic.light(); showStory = true }
        }
    }

    private var authorLabel: some View {
        HStack(spacing: 8) {
            Circle().fill(Color.tealDeep).frame(width: 24, height: 24)
                .overlay {
                    CachedImage(urlString: journey.users?.avatarUrl) { img in
                        img.resizable().scaledToFill().frame(width: 24, height: 24).clipShape(Circle())
                    } placeholder: {
                        Text(String(authorName.prefix(1)).uppercased())
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    }
                }
            Text(authorName)
                .font(BT.footnote)
                .foregroundStyle(Color.ink)
        }
        .contentShape(Rectangle())
    }
}

// Equatable conformance for .equatable() — journey feed items are immutable snapshots;
// same journey.id + same display flags → skip body re-evaluation when parent re-renders
// (e.g. on every ChatStore.load() / refreshTripState cycle).
extension PublishedTripCard: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.journey.id == rhs.journey.id &&
        lhs.featured == rhs.featured &&
        lhs.matchesMyDestination == rhs.matchesMyDestination &&
        lhs.nearby == rhs.nearby
    }
}

// MARK: – STORY VIEWER (pantalla completa de las páginas del trip)

/// Tarjeta del carrusel "Lugares por aquí". El sujeto es el LUGAR: su foto más
/// reciente, cuántas hay y quién puede ayudarte ahí. No dice quién subió la
/// foto — para el viajero eso no cambia nada; sí importa que haya alguien a
/// quien preguntarle.
struct NearbyPlaceCard: View {
    let place: APIPlaceCard
    /// En el Home el pie son los buddies del destino; en el perfil no hay
    /// buddies que mostrar (el sujeto es lo que aportó esa persona), así que
    /// ahí se pasa el conteo de fotos.
    var subtitleOverride: String? = nil
    /// El padre decide CÓMO abrir el mapa (push en su propio NavigationStack).
    /// Antes esta tarjeta lo hacía con .fullScreenCover, que tapa la tab bar
    /// de la app sin excepción — un push dentro del stack existente no.
    var onTap: () -> Void

    /// Un solo ancho para la imagen y el pie. Cuando el texto llevaba su propio
    /// frame MÁS el padding, la tarjeta terminaba más ancha que la foto y el
    /// fondo asomaba como una franja blanca al costado.
    private let cardWidth: CGFloat = 132
    private let previewHeight: CGFloat = 158
    private let textInset: CGFloat = 12

    var body: some View {
        Button { Haptic.light(); onTap() } label: {
            ZStack(alignment: .bottomLeading) {
                photoPreview

                LinearGradient(
                    colors: [.black.opacity(0), .black.opacity(0.75)],
                    startPoint: .center,
                    endPoint: .bottom
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text(place.name)
                        .font(BT.footnoteBold)
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    HStack(alignment: .center, spacing: 6) {
                        if !place.buddies.isEmpty {
                            buddyAvatars
                        }
                        if let label = subtitleOverride ?? place.buddyLabel {
                            let parts = label.components(separatedBy: " en ")
                            VStack(alignment: .leading, spacing: 0) {
                                Text(parts[0])
                                    .font(BT.caption1)
                                    .foregroundStyle(.white.opacity(0.85))
                                    .lineLimit(1)
                                if parts.count > 1 {
                                    Text("en \(parts[1])")
                                        .font(BT.caption1)
                                        .foregroundStyle(.white.opacity(0.85))
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
                .frame(width: cardWidth - textInset * 2, alignment: .leading)
                .padding(.horizontal, textInset)
                .padding(.vertical, 12)
            }
            .frame(width: cardWidth, height: previewHeight)
            // Pendiente: el lugar ya es tuyo y lo ves, pero la comunidad no
            // hasta que se apruebe. Decirlo evita que parezca publicado.
            .overlay(alignment: .topLeading) {
                if place.isPendingApproval {
                    Text("Pendiente de aprobación")
                        .font(BT.caption2)
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.warningAmber.opacity(0.9), in: Capsule())
                        .padding(8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    /// Solo la última foto subida del lugar — un vistazo directo, sin mosaico.
    private var photoPreview: some View {
        CachedImage(urlString: place.coverUrl) { img in
            img.resizable().scaledToFill()
        } placeholder: {
            Rectangle().fill(Color.sandLight)
        }
        .frame(width: cardWidth, height: previewHeight)
        .clipped()
    }

    /// Avatares superpuestos + "+N" con los que no caben.
    private var buddyAvatars: some View {
        let shown  = Array(place.buddies.prefix(4))
        let hidden = place.buddyCount - shown.count
        return HStack(spacing: -6) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, buddy in
                Group {
                    if let url = buddy.avatarUrl {
                        CachedImage(urlString: url) { img in
                            img.resizable().scaledToFill()
                        } placeholder: {
                            Circle().fill(Color.sandLight)
                        }
                    } else {
                        Circle().fill(Color.sandLight)
                            .overlay(Text(buddy.initial).font(.system(size: 9, weight: .bold)).foregroundStyle(Color.ink))
                    }
                }
                .frame(width: 18, height: 18)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.surface, lineWidth: 1.5))
            }
            if hidden > 0 {
                Text("+\(hidden)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.inkMuted)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Color.sandLight))
                    .overlay(Circle().strokeBorder(Color.surface, lineWidth: 1.5))
            }
        }
    }
}

/// Mapa de UN local, con zoom cerrado en su pin — reutiliza el mismo MapPinView
/// que ya usan la ruta del viajero y el detalle de trip, solo con un span mucho
/// más chico para centrarse en el spot en vez de en toda la ciudad.
/// Abre el MISMO mapa que ya existe para "Tu trip" (TripDetailView: el mapa con
/// pines, "N buddies aquí" y el carrusel "Recomendado por la comunidad") —
/// nada nuevo, solo cargado por destination_id en vez de por journey propio.
///
/// Usa un RouteStore local, dedicado a este sheet: el global vive en el árbol
/// de vistas de "Tu trip" y pisarlo aquí rompería esa pantalla al volver.
struct PlaceGuideMapSheet: View {
    let destinationId: String?
    /// Spot a enfocar dentro de la guía. Nil cuando se abre el destino entero
    /// —desde "Lima" en el subtítulo— y no un lugar puntual.
    let focusPlaceId: String?
    let name: String
    let lat: Double?
    let lng: Double?

    /// La X sobre el contenido es SOLO para cuando esto se abre como hoja. Los
    /// tres sitios que lo usan hoy lo empujan en el NavigationStack, donde el
    /// sistema ya pone "Back", así que por defecto no se dibuja.
    ///
    /// Se decide por parámetro y no por el entorno: \.isPresented también es
    /// true en una vista EMPUJADA, así que no distingue los dos casos —ese
    /// intento dejó la X exactamente donde estaba.
    let muestraCerrar: Bool
    /// Solo los lugares de esta categoría (abierto desde Inicio).
    var categoryFilter: String? = nil

    init(destinationId: String?, focusPlaceId: String? = nil, name: String, lat: Double? = nil, lng: Double? = nil, muestraCerrar: Bool = false, categoryFilter: String? = nil) {
        self.categoryFilter = categoryFilter
        self.destinationId = destinationId
        self.focusPlaceId  = focusPlaceId
        self.name          = name
        self.lat           = lat
        self.lng           = lng
        self.muestraCerrar = muestraCerrar
        // La guía del destino se comparte: abrir un lugar no la vuelve a bajar.
        _routeStore = StateObject(wrappedValue: destinationId.map { RouteStore.shared(forDestination: $0) } ?? RouteStore())
    }

    init(place: APIPlaceCard, muestraCerrar: Bool = false) {
        self.init(destinationId: place.destinationId, focusPlaceId: place.id,
                  name: place.name, lat: place.lat, lng: place.lng,
                  muestraCerrar: muestraCerrar)
        // Sin local físico: el panel a pantalla completa, sin mapa (Keyla, 22 Nov 2026).
        if place.noPlace == true { noPlaceCard = place }
        focusCategory = place.category; focusCover = place.coverUrl
    }

    private var noPlaceCard: APIPlaceCard? = nil
    /// El negocio a enfocar armado con nombre y coords, por si no está en la guía cargada.
    private var focusFallback: Place? {
        guard let focusPlaceId, let id = UUID(uuidString: focusPlaceId), let lat, let lng else { return nil }
        return Place(id: id, name: name, description: "", stickerSymbol: "mappin.circle.fill", stickerEmoji: "",
                     category: .culture, categoryName: focusCategory, latitude: lat, longitude: lng,
                     radiusMeters: 50, coverUrl: focusCover)
    }
    private var focusCategory: String? = nil
    private var focusCover: String? = nil

    @StateObject private var routeStore: RouteStore
    @State private var loadState: MapLoadState = .loading
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let card = noPlaceCard {
            NoPlacePanelScreen(spotId: card.id, name: card.name, category: card.category,
                               cover: card.coverUrl, lat: card.lat ?? 0, lng: card.lng ?? 0)
        } else {
            mapBody
        }
    }

    @ViewBuilder private var mapBody: some View {
        Group {
            switch loadState {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .topLeading) { closeButton }
            case .guideAvailable:
                // TripDetailView ya trae su propio botón de volver (chevron
                // flotante sobre el mapa) — no hace falta agregar otro.
                TripDetailView(route: routeStore.route, destinationId: destinationId, focusPlaceId: focusPlaceId,
                               categoryFilter: categoryFilter, focusFallback: focusFallback)
                    .environmentObject(routeStore)
            case .noGuide(let lat, let lng):
                MapPinView(name: name, lat: lat, lng: lng, span: 0.003)
                    .overlay(alignment: .topLeading) { closeButton }
            case .noData:
                fallbackMessage("No tenemos la ubicación de este lugar", icon: "mappin.slash")
                    .overlay(alignment: .topLeading) { closeButton }
            case .error:
                fallbackMessage("No pudimos cargar el mapa", icon: "wifi.exclamationmark")
                    .overlay(alignment: .topLeading) { closeButton }
            }
        }
        .task {
            guard let destId = destinationId else {
                loadState = lat != nil && lng != nil
                    ? .noGuide(lat: lat!, lng: lng!) : .noData
                return
            }
            let t0 = Date()
            loadState = await routeStore.ensureLoaded(destinationId: destId)
            // Lugar en revisión (aún no sale en el mapa público): se agrega para que el
            // mapa abra en él, como en Android (Keyla, 26 Nov 2026).
            if case .guideAvailable = loadState, let fid = focusPlaceId, let la = lat, let ln = lng,
               let uuid = UUID(uuidString: fid),
               !routeStore.route.places.contains(where: { $0.id == uuid }) {
                routeStore.route.places.append(Place(id: uuid, name: name, description: "", stickerSymbol: "mappin",
                                                     stickerEmoji: "", category: .hidden, latitude: la, longitude: ln,
                                                     radiusMeters: 50, coverUrl: OwnerPhotoStore.shared.cover(fid)))
            }
            PerfLog.ms("abrir-lugar", since: t0)
        }
    }

    @ViewBuilder private var closeButton: some View {
        if muestraCerrar {
        Button { dismiss() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color.ink)
                .frame(width: 32, height: 32)
                .background(.thinMaterial, in: Circle())
        }
        .padding(.leading, Spacing.edge)
        .padding(.top, Spacing.md)
        }
    }

    private func fallbackMessage(_ text: String, icon: String) -> some View {
        VStack(spacing: Spacing.sm) {
            Image(systemName: icon)
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(Color.inkMuted)
            Text(text).font(BT.callout).foregroundStyle(Color.inkMuted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.canvas)
    }
}

struct StoryViewerSheet: View {
    // Visor de fotos a pantalla completa (Keyla, 19 Nov 2026): fondo oscuro,
    // barras de progreso, autor y destino arriba, miniaturas abajo.
    // Toque a la izquierda/derecha cambia de foto; deslizar hacia abajo cierra.
    //
    // Publicaciones seguidas (Keyla, 21 Nov 2026): al deslizar después de la
    // última foto pasa a la SIGUIENTE publicación de la lista (y antes de la
    // primera, a la anterior), como en las historias. Todas las fotos de la
    // lista van en un solo carrusel; arriba se ve la publicación actual.
    let journeys: [APIJourney]
    let startIndex: Int
    @Environment(\.dismiss) private var dismiss
    @State private var thumbsById: [String: [String]] = [:]
    @State private var current = 0
    @State private var drag: CGSize = .zero
    @State private var fading = false
    @State private var positioned = false
    /// true cuando quien abre el visor usa la transición nativa de zoom (iOS 18+):
    /// entonces abrir/cerrar y el arrastre hacia abajo los maneja el sistema.
    var systemDismiss = false
    /// En la vista previa de publicar se deja la barra de estado: ocultarla
    /// mueve la pantalla de atrás y la foto "vibraba" al volver a su tarjeta.
    var hidesStatusBar = true
    /// Me gusta y Guardar: no en la vista previa de un trip sin publicar.
    var showsReactions = true
    /// Avisa qué publicación se está viendo: al cerrar, la foto vuelve a SU miniatura.
    var onShowing: (String) -> Void = { _ in }
    /// Con zoom no se cambia de trip ni se cierra al arrastrar: se mira la foto.
    @State private var zoomed = false
    @State private var sharing: ShareTarget?
    @State private var commentsFor: APIJourney? = nil
    /// Abrir ya con los comentarios arriba (ícono de chat de la tarjeta).
    var startWithComments = false
    /// Tarjeta de origen de cada publicación (por id): la foto crece desde ella y
    /// vuelve a ella, el mismo vuelo que el visor de lugares (Keyla, 3 Dic 2026).
    var sourceFrame: ((_ journeyId: String, _ url: String?) -> PhotoSource?)? = nil
    /// Foto de la publicación con la que se abre (la que se veía en el post).
    var startPhoto = 0
    /// Botones fijos de la página de origen: aparecen mientras la foto aterriza.
    var landingChrome: AnyView? = nil
    private enum Phase { case opening, presented, closing }
    @State private var phase: Phase = .presented
    @State private var flightRect: CGRect = .zero
    @State private var flightRadius: CGFloat = 0
    @State private var flightImage: UIImage?
    @State private var flightSource: PhotoSource?
    @State private var backdropLevel: Double = 1

    /// Una sola publicación (como antes).
    init(journey: APIJourney) { self.init(journeys: [journey], start: journey) }

    /// Con miniatura de origen (zoom nativo en iOS 18+).
    init(journeys: [APIJourney], start: APIJourney, systemDismiss: Bool, startWithComments: Bool = false,
         onShowing: @escaping (String) -> Void = { _ in }, sourceFrame: ((_ journeyId: String, _ url: String?) -> PhotoSource?)? = nil) {
        self.init(journeys: journeys, start: start)
        self.systemDismiss = systemDismiss
        self.startWithComments = startWithComments
        self.onShowing = onShowing
        self.sourceFrame = sourceFrame
        // Con comentarios al abrir, la foto no vuela: sube el panel.
        _phase = State(initialValue: sourceFrame == nil || startWithComments ? .presented : .opening)
    }

    /// Una lista (perfil, Comunidad): se abre en `start` y sigue con las demás.
    init(journeys: [APIJourney], start: APIJourney) {
        let list = journeys.isEmpty ? [start] : journeys
        self.journeys = list
        self.startIndex = list.firstIndex(where: { $0.id == start.id }) ?? 0
    }

    /// Una página por foto: (publicación, foto dentro de ella, url).
    struct Page: Hashable { let j: Int; let p: Int; let url: String? }

    private var pages: [Page] {
        StoryPages.make(counts: journeys.map { thumbs(of: $0).count }) { j, p in
            let t = thumbs(of: journeys[j]); return t.isEmpty ? journeys[j].destination?.coverUrl : t[p]
        }
    }

    private func thumbs(of j: APIJourney) -> [String] { thumbsById[j.id] ?? j.pageThumbs ?? [] }

    private var page: Page? { pages.indices.contains(current) ? pages[current] : nil }
    private var journey: APIJourney { journeys[page?.j ?? startIndex] }
    private var thumbs: [String] { thumbs(of: journey) }
    private var photoIndex: Int { page?.p ?? 0 }

    private var destName: String { journey.destination?.name ?? journey.place?.name ?? journey.title ?? "Mi viaje" }
    private var authorName: String { (journey.users?.fullName ?? "Viajero").capitalized }

    private var backdrop: Double { fading ? 0 : backdropLevel * PhotoDismissPhysics.backdrop(forDrag: drag.height) }
    private var flying: Bool { phase != .presented && flightImage != nil }
    private func cachedImage(_ url: String?) -> UIImage? { url.flatMap(URL.init(string:)).flatMap { ImageCache.shared.get($0) } }

    private func openFlight() async {
        guard phase == .opening else { return }
        guard journeys.indices.contains(startIndex),
              let src = sourceFrame?(journeys[startIndex].id, page?.url),
              let img = cachedImage(page?.url) else {
            backdropLevel = 0
            phase = .presented
            withAnimation(.easeOut(duration: 0.2)) { backdropLevel = 1 }
            return
        }
        flightSource = src
        flightImage = img
        flightRect = src.imageRect(aspect: PhotoGeometry.aspect(img))
        flightRadius = src.cornerRadius
        backdropLevel = 0
        src.store.hidden = src.key
        try? await Task.sleep(for: .milliseconds(16))
        withAnimation(PhotoFlight.open, completionCriteria: .logicallyComplete) {
            flightRect = PhotoGeometry.viewerRect(img)
            flightRadius = 0
            backdropLevel = 1
        } completion: { phase = .presented }
    }

    private var chrome: Double { zoomed || fading || phase != .presented ? 0 : max(0, 1 - Double(max(drag.height, 0)) / 150) }

    var body: some View {
        ZStack {
            Color.black.opacity(backdrop).ignoresSafeArea()

            // La foto sigue al dedo (también de lado) y se achica al bajar.
            photos
                .offset(drag)
                .scaleEffect(PhotoDismissPhysics.scale(forDrag: drag.height))
                // Con comentarios abiertos la foto sube y se achica: sigue a la vista.
                .scaleEffect(commentsFor != nil ? 0.42 : 1)
                .offset(y: commentsFor != nil ? -205 : 0)
                .opacity(flying ? 0 : 1)

            if flying, let img = flightImage { PhotoFlightLayer(image: img, rect: flightRect, radius: flightRadius) }
            if flying { PhotoLandingChrome(chrome: landingChrome, visibility: 1 - backdropLevel) }

            VStack(spacing: 0) {
                topBar
                Spacer()
                // Rediseño «Comunidad · Foto completa» (Keyla, 1 Dic 2026): texto con
                // título en negrita, lugares etiquetados y la fila de acciones.
                VStack(alignment: .leading, spacing: 10) {
                    let title = journey.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let desc = journey.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !title.isEmpty || !desc.isEmpty {
                        (Text(title.isEmpty ? "" : title + (desc.isEmpty ? "" : ". ")).font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
                         + Text(desc).font(.system(size: 15)).foregroundColor(.white.opacity(0.92)))
                            .lineLimit(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let tags = journey.spotNames, !tags.isEmpty {
                        TagFlow(spacing: 8) {
                            ForEach(tags, id: \.self) { t in
                                HStack(spacing: 6) {
                                    LocationPin(size: 14, color: .white)
                                    Text(t).font(.system(size: 13, weight: .medium))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12).frame(height: 34)
                                .background(.white.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                    if showsReactions {
                        HStack {
                            TripReactionButtons(journey: journey, onDark: true)
                            // Comentarios (migración 047).
                            Button { Haptic.light(); withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { commentsFor = journey } } label: {
                                Image(systemName: "bubble.left").font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(.white).frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Comentarios")
                            Spacer()
                            Button { sharing = ShareTarget.post(journey, author: authorName, place: destName, photo: nil) } label: {
                                Image(systemName: "square.and.arrow.up").font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(.white).frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Compartir")
                        }
                        .padding(.top, 6)
                        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.14)).frame(height: 1) }
                    }
                }
                .padding(.horizontal, Spacing.edge)
                .padding(.top, 40)
                .padding(.bottom, thumbs.count > 1 ? 0 : 16)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                .id("info-\(journey.id)")
                if thumbs.count > 1 { thumbStrip }
            }
            .opacity(chrome)
            .allowsHitTesting(!zoomed)
            .animation(.easeInOut(duration: 0.2), value: zoomed)
        }
        // Comentarios: el panel blanco sube desde abajo sobre la foto, sin abrir
        // otra pantalla (Keyla, 1 Dic 2026). Bajarlo vuelve a la foto completa.
        .overlay(alignment: .bottom) {
            if let j = commentsFor {
                TripCommentsView(journey: j, embedded: true,
                                 onClose: { withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { commentsFor = nil } })
                    .id(j.id)
                    .transition(.move(edge: .bottom))
                    .ignoresSafeArea(.container, edges: .bottom)
            }
        }
        .allowsHitTesting(phase == .presented)
        .onDisappear { flightSource?.store.hidden = nil }
        .interactiveDismissDisabled(commentsFor != nil)
        .sheet(item: $sharing) { CompartirSheet(target: $0) }
        .statusBarHidden(hidesStatusBar && phase != .closing)
        // Fondo transparente: al arrastrar se ve la pantalla de abajo.
        .presentationBackground(.clear)
        // Vertical (Keyla, 21 Nov 2026): arriba = siguiente trip, abajo = cerrar,
        // siempre. Con zoom nativo (iOS 18+) el cierre hacia abajo lo hace el
        // sistema y la foto vuelve a su miniatura; aquí solo se maneja "arriba".
        .simultaneousGesture(
            DragGesture(minimumDistance: 15)
                .onChanged { v in
                    guard commentsFor == nil, !zoomed, !systemDismiss, v.translation.height > 0,
                          abs(v.translation.height) > abs(v.translation.width) || drag != .zero else { return }
                    drag = v.translation
                }
                .onEnded { v in
                    guard commentsFor == nil, !zoomed else { return }
                    let vertical = abs(v.translation.height) > abs(v.translation.width) * 1.5
                    if vertical, v.translation.height < -90 { jumpPublication(1); return }
                    guard !systemDismiss, drag != .zero else { return }
                    if PhotoDismissPhysics.shouldDismiss(dy: v.translation.height, predictedDy: v.predictedEndTranslation.height) {
                        closeSmoothly()
                    } else {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { drag = .zero }
                    }
                }
        )
        .onChange(of: current) { _, _ in
            if let store = flightSource?.store, let k = sourceFrame?(journey.id, page?.url)?.key { store.hidden = k }
        }
        .onChange(of: journey.id) { _, id in
            onShowing(id)
            // Se oculta la tarjeta de la publicación que se ve ahora (vuelve a SU lugar).
            if let store = flightSource?.store ?? sourceFrame?(id, page?.url)?.store { store.hidden = sourceFrame?(id, page?.url)?.key }
        }
        .onAppear {
            // Empieza en la primera foto de la publicación tocada.
            if !positioned {
                let first = pages.firstIndex(where: { $0.j == startIndex }) ?? 0
                let n = first + startPhoto
                current = pages.indices.contains(n) && pages[n].j == startIndex ? n : first
                positioned = true
            }
            if startWithComments, commentsFor == nil, journeys.indices.contains(startIndex) {
                commentsFor = journeys[startIndex]
            }
        }
        .task { await openFlight() }
        .task { await loadThumbs() }
    }

    /// Fotos que faltan: primero la publicación abierta, luego sus vecinas.
    private func loadThumbs() async {
        let order = [startIndex, startIndex + 1, startIndex - 1] + Array(journeys.indices)
        var seen = Set<Int>()
        for i in order where journeys.indices.contains(i) && seen.insert(i).inserted {
            let j = journeys[i]
            if let pt = j.pageThumbs, !pt.isEmpty { ImagePrefetcher.prefetch(Array(pt.prefix(3))); continue }
            guard thumbsById[j.id] == nil else { continue }
            let fetched = (try? await APIClient.shared.fetchJourneyPages(journeyId: j.id))?.map(\.thumbnailUrl) ?? []
            if Task.isCancelled { return }
            // Mantener la foto que se está viendo aunque cambie el número de páginas.
            let keep = page
            thumbsById[j.id] = fetched
            if let keep, let n = pages.firstIndex(where: { $0.j == keep.j && ($0.p == keep.p || keep.url == nil) }) { current = n }
            ImagePrefetcher.prefetch(Array(fetched.prefix(3)))
        }
    }

    @ViewBuilder private var photos: some View {
        TabView(selection: $current) {
            ForEach(Array(pages.enumerated()), id: \.offset) { i, pg in
                // Foto con zoom (pellizcar o doble toque), la misma en todos los
                // visores. Toque izquierda atrás, derecha adelante; va en la
                // página y no encima: una capa encima se tragaba el deslizar.
                ZoomablePhoto(urlString: pg.url,
                              onZoomChange: { zoomed = $0 },
                              onTap: { x in step(x < 0.5 ? -1 : 1) })
                // Toda la pantalla, igual que el vuelo: sin saltito al aterrizar (3 Dic 2026).
                .ignoresSafeArea()
                .tag(i)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea()
        .onChange(of: current) { old, new in
            if pages.indices.contains(old), pages.indices.contains(new), pages[old].j != pages[new].j { Haptic.medium() }
        }
    }

    private func step(_ d: Int) {
        let n = current + d
        // Después de la última foto de la última publicación, se cierra.
        guard pages.indices.contains(n) else { if d > 0 { closeSmoothly() }; return }
        Haptic.light()
        withAnimation(.easeInOut(duration: 0.25)) { current = n }
    }

    /// Cierre suave sin transición nativa: la foto baja y se desvanece con el
    /// fondo, y recién entonces se quita la pantalla (sin el deslizar genérico).
    private func closeSmoothly() {
        guard phase == .presented else { return }
        if !zoomed, commentsFor == nil, let src = sourceFrame?(journey.id, page?.url), let img = cachedImage(page?.url) {
            phase = .closing
            flightSource = src
            src.store.hidden = src.key
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) {
                flightImage = img
                flightRect = PhotoGeometry.draggedRect(img, drag: drag, scale: PhotoDismissPhysics.scale(forDrag: drag.height))
                flightRadius = 0
                backdropLevel = PhotoDismissPhysics.backdrop(forDrag: drag.height)
                drag = .zero
            }
            withAnimation(PhotoFlight.close, completionCriteria: .logicallyComplete) {
                flightRect = src.imageRect(aspect: PhotoGeometry.aspect(img))
                flightRadius = src.cornerRadius
                backdropLevel = 0
            } completion: {
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { src.store.hidden = nil; dismiss() }
            }
            return
        }
        flightSource?.store.hidden = nil
        if systemDismiss { dismiss(); return }
        withAnimation(.easeOut(duration: 0.22)) {
            drag.height += 260
            fading = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { dismiss() }
        }
    }

    /// Primera foto de la publicación siguiente (+1) o anterior (-1).
    private func jumpPublication(_ d: Int) {
        let j = (page?.j ?? startIndex) + d
        guard let n = pages.firstIndex(where: { $0.j == j }) else { if d > 0 { closeSmoothly() }; return }
        Haptic.medium()
        withAnimation(.easeInOut(duration: 0.25)) { current = n }
    }

    private func goTo(photo p: Int) {
        if let n = pages.firstIndex(where: { $0.j == (page?.j ?? startIndex) && $0.p == p }) {
            Haptic.light(); withAnimation { current = n }
        }
    }

    private var topBar: some View {
        VStack(spacing: 12) {
            if thumbs.count > 1 {
                HStack(spacing: 4) {
                    ForEach(0..<thumbs.count, id: \.self) { i in
                        Capsule()
                            .fill(i <= photoIndex ? Color.white : Color.white.opacity(0.3))
                            .frame(height: 3)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: photoIndex)
            }
            HStack(spacing: 10) {
                Circle().fill(Color.paleSage).frame(width: 36, height: 36)
                    .overlay {
                        CachedImage(urlString: journey.users?.avatarUrl) { img in
                            img.resizable().scaledToFill().frame(width: 36, height: 36).clipShape(Circle())
                        } placeholder: {
                            Text(String(authorName.prefix(1)))
                                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.brand)
                        }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(authorName).font(BT.footnoteBold).foregroundStyle(.white)
                        .id(journey.id)
                    Text([destName, RelativeAgo.text(journey.createdAt),
                          thumbs.count > 1 ? "\(photoIndex + 1) de \(thumbs.count)" : nil]
                            .compactMap { $0 }.joined(separator: " · "))
                        .font(BT.caption1).foregroundStyle(.white.opacity(0.75))
                }
                Spacer()
                // Seguir (rediseño): no en mi propio trip ni para invitados.
                if showsReactions, Session.isVerified, let uid = journey.users?.id,
                   uid.lowercased() != Session.travelerId?.lowercased() {
                    ViewerFollowButton(travelerId: uid)
                }
                Button { closeSmoothly() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.white.opacity(0.18), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cerrar")
            }
        }
        .padding(.horizontal, Spacing.edge)
        .padding(.top, 8)
        .padding(.bottom, 24)
        .background(LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea())
    }

    private var thumbStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(thumbs.enumerated()), id: \.offset) { i, url in
                        CachedImage(urlString: url) { img in
                            img.resizable().scaledToFill()
                        } placeholder: { Color.white.opacity(0.1) }
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(i == photoIndex ? Color.white : .clear, lineWidth: 2))
                        .opacity(i == photoIndex ? 1 : 0.55)
                        .id(i)
                        .onTapGesture { goTo(photo: i) }
                    }
                }
                .padding(.horizontal, Spacing.edge)
                .padding(.vertical, 12)
            }
            .onChange(of: photoIndex) { _, n in withAnimation { proxy.scrollTo(n, anchor: .center) } }
        }
        .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea())
    }
}

// MARK: – COMMUNITY POST

struct CommunityPost: Identifiable {
    let id = UUID()
    let authorName: String
    let authorAvatar: String
    let location: String
    let timeAgo: String
    let coverEmoji: String
    let gradientColors: [Color]
    let likes: Int

    // Real posts loaded from API — empty until backend provides data
    static let live: [CommunityPost] = []
}

// MARK: – COMMUNITY POST CARD
// Editorial photo card. Apple Journal–inspired. No floating badges.

// MARK: – NEXT TRIP ROW
// Compact strip shown below ActiveTripCard when a planning trip is waiting

// MARK: – ACTIVE TRIP CARD
// Shown in Inicio when user has a journey with status "active"

struct ActiveTripCard: View {
    let journey: APIJourney
    var match: APIMatch? = nil
    var pendingReply: Bool = false
    var statusText: String = "EN CURSO"
    // Prueba social: buddies que ayudaron en este destino (estado sin buddy)
    var recentHelperName: String? = nil
    var recentHelperTimeAgo: String? = nil
    var recentHelperAvatars: [String?] = []   // urls para el cluster
    var recentHelperTotal: Int = 0
    var onContactBuddy: (() -> Void)? = nil
    var onOpenDetail: (() -> Void)? = nil

    private var coverURL: URL? {
        guard let s = journey.destination?.coverUrl else { return nil }
        return URL(string: s)
    }
    private var tripTitle: String {
        journey.destination?.name ?? journey.title ?? "Tu publicación"
    }
    private var buddyName: String {
        TravelerAlias.shortDisplayName(realName: match?.buddy?.fullName,
                                       id: match?.buddy?.id ?? match?.buddyId)
    }
    private var buddyAvatarURL: URL? {
        guard let s = match?.buddy?.avatarUrl else { return nil }
        return URL(string: s)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {

                // Foto de fondo
                CachedImage(url: coverURL) { img in
                    img.resizable().scaledToFill()
                } placeholder: { fallback }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()

                // Gradiente inferior
                LinearGradient(
                    colors: [.clear, .black.opacity(0.55)],
                    startPoint: .center, endPoint: .bottom
                )

                // Tap zone: imagen/mapa → TripDetail
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { Haptic.light(); onOpenDetail?() }

                // Top bar: EN CURSO badge (top-right)
                HStack {
                    Spacer()
                    HStack(spacing: 5) {
                        Circle().fill(Color.onlineGreen).frame(width: 6, height: 6)
                        Text(statusText)
                            .font(BT.eyebrow)
                            .tracking(1)
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                }
                .padding(.horizontal, Spacing.md)
                .padding(.top, Spacing.md)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                // Título + panel inferior
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    Text(tripTitle)
                        .font(BT.title1)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    // ── Layout único: prueba social (izq) + círculo de acción (der) ──
                    HStack(spacing: 12) {
                        // Actividad de la comunidad — solo si existe (sin texto de relleno)
                        if let helper = recentHelperName {
                            VStack(alignment: .leading, spacing: 7) {
                                HStack(spacing: -8) {
                                    ForEach(Array(recentHelperAvatars.prefix(3).enumerated()), id: \.offset) { _, s in
                                        socialAvatar(urlString: s)
                                    }
                                    if recentHelperTotal > 3 {
                                        Text("+\(recentHelperTotal - 3)")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.white)
                                            .frame(width: 26, height: 26)
                                            .background(.ultraThinMaterial, in: Circle())
                                            .overlay(Circle().stroke(.white.opacity(0.4), lineWidth: 1.5))
                                    }
                                }
                                (Text(helper).font(BT.footnoteBold).foregroundStyle(.white)
                                 + Text(" ayudó aquí").font(BT.footnote).foregroundStyle(.white.opacity(0.8))
                                 + Text(recentHelperTimeAgo.map { " · \($0)" } ?? "").font(BT.caption1).foregroundStyle(.white.opacity(0.6)))
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 8)

                        // Círculo de acción: foto del buddy (asignado) o ícono (buscar)
                        Button {
                            Haptic.medium()
                            onContactBuddy?()
                        } label: {
                            ZStack(alignment: .topTrailing) {
                                if match != nil {
                                    // Foto del buddy asignado → abre el chat
                                    Circle()
                                        .fill(Color.sandLight)
                                        .frame(width: 48, height: 48)
                                        .overlay {
                                            if buddyAvatarURL != nil {
                                                CachedImage(url: buddyAvatarURL) { img in
                                                    img.resizable().scaledToFill()
                                                } placeholder: { Color.sandLight }
                                                .frame(width: 48, height: 48)
                                                .clipShape(Circle())
                                            } else {
                                                Image(systemName: "person.fill")
                                                    .font(.system(size: 20))
                                                    .foregroundStyle(Color.sand)
                                            }
                                        }
                                        .overlay(Circle().stroke(.white, lineWidth: 2))
                                    if pendingReply {
                                        Circle()
                                            .fill(Color.errorRed)
                                            .frame(width: 13, height: 13)
                                            .overlay(Circle().stroke(.white, lineWidth: 1.5))
                                            .offset(x: 3, y: -3)
                                    }
                                } else {
                                    Image(systemName: "person.wave.2.fill")
                                        .font(.system(size: 18, weight: .medium))
                                        .foregroundStyle(.black)
                                        .frame(width: 48, height: 48)
                                        .background(.white)
                                        .clipShape(Circle())
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(Spacing.md)
                .background(
                    LinearGradient(
                        colors: [.black.opacity(0), .black.opacity(0.78)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
            }
        }
        .frame(maxHeight: 340)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
        .cardShadow()
    }

    // Avatar pequeño con borde para el cluster de prueba social sobre la foto
    private func socialAvatar(urlString: String?) -> some View {
        Circle()
            .fill(Color.sandLight)
            .frame(width: 26, height: 26)
            .overlay {
                if let s = urlString {
                    CachedImage(urlString: s) { img in
                        img.resizable().scaledToFill()
                    } placeholder: { Color.sandLight }
                    .frame(width: 26, height: 26)
                    .clipShape(Circle())
                } else {
                    Image(systemName: "person.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.sand)
                }
            }
            .overlay(Circle().stroke(.white.opacity(0.6), lineWidth: 1.5))
    }

    private var fallback: some View {
        LinearGradient(colors: [Color.tealDeep, Color.teal],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: – Shared trip arrival phrasing
// Una sola fórmula de fecha para todos los tabs (cohesión).
func tripArrivalLine(_ date: Date?) -> String {
    guard let date else { return "Fecha por confirmar" }
    let cal = Calendar.current
    if cal.isDateInToday(date)    { return "Llegas hoy" }
    if cal.isDateInTomorrow(date) { return "Llegas mañana" }
    return "Llegas el \(BuddyFormat.dayDeShortMonth.string(from: date))"
}

// MARK: – TRIP HERO BANNER (compartido: Home + Tu trip)
// Foto + scrim superior e inferior + badge + título + fecha. Mismo objeto en todos
// los tabs → la tarjeta del trip se siente "la misma cosa" donde aparezca.

struct TripHeroBanner: View {
    let coverUrl: String?
    let title: String
    let dateLine: String
    var statusText: String? = "PLANIFICADO"
    var statusColor: Color = Color.accent
    var topEyebrow: String? = nil
    var height: CGFloat = 200
    var trailing: (() -> AnyView)? = nil

    var body: some View {
        CachedImage(urlString: coverUrl) { img in
            img.resizable().scaledToFill()
        } placeholder: {
            LinearGradient(colors: [Color.tealDeep, Color.teal],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipped()
        // Scrims como overlays acotados al alto de la foto (no se desbordan
        // sobre la tarjeta blanca de abajo).
        .overlay(alignment: .top) {
            LinearGradient(colors: [.black.opacity(0.4), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 84)
                .frame(maxWidth: .infinity)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            LinearGradient(
                stops: [
                    .init(color: .clear,               location: 0.0),
                    .init(color: .black.opacity(0.22), location: 0.5),
                    .init(color: .black.opacity(0.60), location: 1.0)
                ],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: 120)
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
        }
        // Eyebrow + estado
        .overlay(alignment: .top) {
            HStack(alignment: .top) {
                if let topEyebrow {
                    Text(topEyebrow)
                        .font(BT.eyebrow).tracking(1.5)
                        .foregroundStyle(.white)
                }
                Spacer()
                if let statusText {
                    HStack(spacing: 5) {
                        Circle().fill(statusColor).frame(width: 6, height: 6)
                        Text(statusText)
                            .font(BT.eyebrow).tracking(1).foregroundStyle(.white)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.ultraThinMaterial).clipShape(Capsule())
                }
            }
            .padding(.horizontal, Spacing.md).padding(.top, Spacing.md)
        }
        // Título + fecha + acción opcional
        .overlay(alignment: .bottom) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(BT.title1).foregroundStyle(.white).lineLimit(1)
                    Text(dateLine)
                        .font(BT.footnoteBold).foregroundStyle(.white.opacity(0.9))
                }
                Spacer()
                if let trailing { trailing() }
            }
            .padding(Spacing.md)
        }
        .clipped()
    }
}

// MARK: – BUDDY READINESS ROW (compartido: Home + Tu trip)
// El corazón del producto: alguien ya está listo para recibirte.

struct BuddyReadinessRow: View {
    let count: Int?
    let placeName: String

    var text: String? {
        guard let c = count else { return nil }
        if c <= 0 { return "Siempre que tengas una duda, puedes contactar a un buddy." }
        return c == 1
            ? "1 buddy en \(placeName) disponible si tienes dudas"
            : "\(c) buddies en \(placeName) disponibles si tienes dudas"
    }

    var body: some View {
        if let text {
            HStack(spacing: 8) {
                Circle().fill(Color.onlineGreen).frame(width: 7, height: 7)
                Text(text)
                    .font(BT.subhead.weight(.semibold))
                    .foregroundStyle(Color.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, 13)
        }
    }
}

// MARK: – PENDING TRIP CARD



// MARK: – REGISTER TRIP SHEET


// MARK: – HOME VILLA RICA (filas)

struct HomeCategoryRoute: Hashable {
    let name: String
}

/// Inicio en filas horizontales. Reglas (villarica-ux-ui, villarica-ios):
/// fondo blanco, verde solo en títulos y acción principal, etiquetas
/// factuales, una fila por categoría SOLO con 3 o más lugares (las chicas se
/// juntan en "Más para descubrir"), rotación neutral dentro de cada fila.
struct HomeRowsView: View {
    /// «Así funciona» se ve hasta que la persona la cierra (Keyla, 12 Dic 2026).
    @SavedSetting("inicio.firstVisitSeen") private var firstVisitSeen = false
    let cards: [APIPlaceCard]
    let placeName: String?
    let reshuffleToken: Int
    let showsLocationPrompt: Bool
    let locationPrompt: AnyView
    let activeBuddyName: String?
    let activeBuddyHasUnread: Bool
    let onOpenBuddyChat: () -> Void
    let onOpenPlace: (APIPlaceCard) -> Void
    let onOpenCategory: (String) -> Void
    /// Tocar un producto o servicio abre su detalle directo, no la ficha del negocio
    /// (Keyla, 2 Dic 2026). Sin esto, se abre el lugar como antes.
    var onOpenProduct: ((LocalProductTile) -> Void)? = nil
    /// «Planificar viaje» abre «Pedir reserva» directo (tablero «Pedir reserva (viajero)» 1 · Ruta,
    /// Keyla 17 Dic 2026). El dueño también la ve, sin «Enviar solicitud».
    private func planTrip(_ t: LocalProductTile) {
        let pres = t.pres ?? t.product.presentations?.first { $0.visible != false && $0.price != nil }
        guard let pres else { openTile(t); return }
        reserveTrip = ServiceReserveRoute(card: t.card, product: t.product, pres: pres)
    }

    private func openTile(_ t: LocalProductTile) {
        if let onOpenProduct { onOpenProduct(t); return }
        ProductFocus.set(spotId: t.card.id, productId: t.product.id, presentationId: t.pres?.id)
        onOpenPlace(t.card)
    }
    /// Foto de portada del destino (la de Villa Rica que ya está en la base).
    var heroImageUrl: String? = nil
    /// Eslogan del destino (destination.slogan). Sin eslogan no hay frase.
    var heroSlogan: String? = nil

    @State private var query = ""
    @State private var reserveTrip: ServiceReserveRoute?
    /// Fila "Productos locales" (Keyla, 23 Nov 2026): una tarjeta por
    /// presentación de los negocios de la zona, como en su panel.
    @State private var localProducts: [LocalProductTile] = []
    /// Cuántas vueltas del feed «Descubre un poco más» ya se mostraron.
    @State private var heroPhoto: String?
    @State private var touristChecked = false
    @State private var feedPages = 1
    /// Nombre para «Hola, …» en la cabecera.
    /// Fila "Servicios locales" (Keyla, 28 Nov 2026): lo que ofrecen transporte,
    /// guías, centros recreativos y hospedaje, aparte de los productos.
    @State private var localServices: [LocalProductTile] = []
    /// Todos los tours y viajes, por negocio: la sección «Transporte» los muestra juntos.
    @State private var transportTiles: [LocalProductTile] = []
    /// Todo lo que ofrecen los negocios de la zona, para Buscar. Las filas de Inicio se
    /// cortan para no repetir tienda; Buscar no debe perder ninguno (Keyla, 17 Dic 2026).
    @State private var searchProducts: [LocalProductTile] = []
    /// Coincidencias en productos: id del lugar -> productos que coinciden.
    @State private var productHits: [String: [ProductSearchHit.P]] = [:]
    @FocusState private var searchFocused: Bool
    /// Cuánto subió la portada. Cuando la foto ya pasó, una franja tapa la
    /// zona de la hora para que el contenido no se lea debajo de ella.
    // Solo si la portada ya pasó bajo la hora. Antes se guardaba la posición en cada
    // cuadro y todo Inicio se redibujaba al hacer scroll: se sentía trabado (Keyla, 14 Dic 2026).
    @State private var pastHero = false

    /// Herramientas de BuddyApp (buddies, QR, recuerdos) que Villa Rica V1 no
    /// muestra. Un solo interruptor para volver a encenderlas.
    static let showsBuddyTools = false
    /// Ruta de "Ver todos" en Cerca de ti (no es una categoría real).
    static let nearbyRoute = "Cerca de ti"

    /// Búsqueda inteligente (Keyla, 20 Nov 2026): sin tildes ni mayúsculas,
    /// todas las palabras, y también en los productos de cada lugar.
    private var searchResults: [APIPlaceCard] {
        // También los lugares turísticos de la guía (cataratas, miradores): salen en
        // Inicio pero no vienen en el feed, y la búsqueda no los encontraba
        // (auditoría, 29 Nov 2026).
        let ids = Set(local.map { $0.id.lowercased() })
        let pool = local + guideTourist.filter { !ids.contains($0.id.lowercased()) }
        return PlaceSearch.results(pool, query: query,
                            text: { "\($0.name) \($0.category ?? "")" },
                            hasProductHit: { productHits[$0.id.lowercased()] != nil })
    }

    private func loadProductHits(_ q: String) async {
        let t = q.trimmingCharacters(in: .whitespaces)
        guard t.count >= 2 else { productHits = [:]; return }
        try? await Task.sleep(nanoseconds: 300_000_000)   // espera a que deje de escribir
        guard !Task.isCancelled,
              let hits = try? await APIClient.shared.searchProducts(t) else { return }
        productHits = Dictionary(hits.map { ($0.spotId.lowercased(), $0.products) }, uniquingKeysWith: { a, _ in a })
    }

    /// Categorías de lugares públicos, sin un negocio detrás.
    static let touristCategories: Set<String> = ["Naturaleza", "Miradores", "Plaza y centro"]
    /// Salen de la guía del destino (todos los lugares curados), no del feed:
    /// el feed solo trae lugares con fotos de viajeros y las cataratas no
    /// tienen. Respaldo: los del feed con esas categorías.
    /// Arranca con los lugares de la última vez: la portada sale con foto al
    /// instante, sin el bloque verde mientras llega la red (Keyla, 13 Dic 2026).
    @State private var guideTourist: [APIPlaceCard] = HeroPlacesCache.load()
    /// Negocios que activaron «Lugar turístico» (Keyla, 3 Dic 2026): también salen en esta fila.
    @State private var touristBusinessIds: [String: String] = [:]
    private var touristPlaces: [APIPlaceCard] {
        let base = guideTourist.isEmpty ? local.filter { Self.touristCategories.contains(Self.categoryName($0)) } : guideTourist
        var seen = Set(base.map { $0.id.lowercased() })
        let extra = local.filter { touristBusinessIds[$0.id.lowercased()] != nil && seen.insert($0.id.lowercased()).inserted }
        return base + extra
    }
    private var touristDestinationId: String? {
        let ids = local.compactMap(\.destinationId)
        return Dictionary(grouping: ids, by: { $0 }).max { $0.value.count < $1.value.count }?.key
    }
    private func loadTouristPlaces(destinationId id: String) async {
        let store = RouteStore.shared(forDestination: id)
        _ = await store.ensureLoaded(destinationId: id)
        let destName = local.first { $0.destinationId == id }?.destinationName
        let origin: CLLocation? = origin
        guideTourist = store.route.places
            .filter { Self.touristCategories.contains($0.categoryName ?? "") }
            .map { p in
                let d = origin.map { Int($0.distance(from: CLLocation(latitude: p.latitude, longitude: p.longitude))) }
                return APIPlaceCard(id: p.id.uuidString.lowercased(), name: p.name, destinationId: id, destinationName: destName,
                                    lat: p.latitude, lng: p.longitude, distanceMeters: d,
                                    coverUrl: p.coverUrl, coverUrls: p.coverUrl.map { [$0] }, coverPhotos: nil,
                                    coverAuthorName: nil, coverAuthorAvatarUrl: nil, category: p.categoryName,
                                    photoCount: p.coverUrl == nil ? 0 : 1, isNew: false, buddyCount: 0, buddies: [])
            }
        HeroPlacesCache.save(guideTourist)
    }

    static func categoryName(_ card: APIPlaceCard) -> String {
        let c = card.category?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return c.isEmpty ? "Otros lugares" : c
    }

    /// Orden neutral: estable mientras no cambie el token, distinto en cada
    /// re-tap de Inicio. No usa popularidad ni historial.
    private func rotated(_ items: [APIPlaceCard]) -> [APIPlaceCard] {
        items.sorted { a, b in
            var ha = Hasher(); ha.combine(a.id); ha.combine(reshuffleToken)
            var hb = Hasher(); hb.combine(b.id); hb.combine(reshuffleToken)
            return ha.finalize() < hb.finalize()
        }
    }

    /// Radio del Home: los lugares de otra ciudad (p. ej. Lima a 240 km) no
    /// son "para descubrir" aquí. Sin distancia conocida se conservan.
    static let localRadiusMeters = 30_000
    /// "Cerca de ti" = a pocos minutos.
    static let nearbyRadiusMeters = 3_000

    /// Centro de Villa Rica (destination.lat/lng en la base).
    static let villaRicaCenter = CLLocation(latitude: -10.7351432, longitude: -75.2676019)
    /// Sin ubicación o lejos de Villa Rica (Keyla, 29 Nov 2026): todo se mide desde el
    /// centro y la fila se llama "En el centro de Villa Rica".
    private var userInVillaRica: Bool {
        guard let u = LocationService.current?.userLocation else { return false }
        return u.distance(from: Self.villaRicaCenter) <= Double(Self.localRadiusMeters)
    }
    @ObservedObject private var originChoice = HomeOriginChoice.shared
    /// Lejos de Villa Rica y eligió su ciudad en «Tu destino» (Keyla, 2 Dic 2026):
    /// Inicio muestra los lugares de donde está.
    private var showingMyCity: Bool {
        originChoice.useMyCity && LocationService.current?.userLocation != nil && !userInVillaRica
    }
    /// Todo se mide desde el usuario (en Villa Rica o en su ciudad elegida).
    private var centeredOnUser: Bool { userInVillaRica || showingMyCity }
    private var origin: CLLocation { centeredOnUser ? LocationService.current!.userLocation! : Self.villaRicaCenter }
    private var originCards: [APIPlaceCard] {
        if userInVillaRica { return cards }
        let from = origin
        return cards.map { c -> APIPlaceCard in
            var c = c
            if let la = c.lat, let lo = c.lng {
                c.distanceMeters = Int(from.distance(from: CLLocation(latitude: la, longitude: lo)))
            }
            return c
        }
        .sorted { ($0.distanceMeters ?? .max) < ($1.distanceMeters ?? .max) }
    }

    /// Lugares de la zona. Si no hay ninguno cerca (otra ciudad, sin GPS), se
    /// muestra todo para no dejar el Home vacío.
    private var local: [APIPlaceCard] {
        // Los que ENTREGAN aquí cuentan como de la zona aunque estén lejos
        // (cobertura del negocio, Keyla 22 Nov 2026): salen en su fila de
        // categoría con "A domicilio".
        let all = originCards
        let near = all.filter { $0.delivers == true || ($0.distanceMeters ?? 0) <= Self.localRadiusMeters }
        // En su propia ciudad se muestra solo lo de allí, aunque sea poco.
        if showingMyCity { return near }
        return near.isEmpty ? all : near
    }

    private var nearby: [APIPlaceCard] {
        // "Cerca de ti" es distancia: los que solo entregan aquí no van en esta fila.
        // Solo lo que de verdad está cerca: hasta 3 km (Keyla, 24 Nov 2026: "11 km no es cerca de ti").
        Array(local.filter { ($0.distanceMeters ?? .max) <= Self.nearbyRadiusMeters && $0.delivers != true }
            .sorted { ($0.distanceMeters ?? .max) < ($1.distanceMeters ?? .max) }
            .prefix(10))
    }

    /// Velocidad: baja por adelantado la guía de los destinos que se ven en
    /// Inicio (máximo 2), así abrir un lugar no espera a la red.
    private var prefetchKey: String {
        Array(Set(local.prefix(12).compactMap(\.destinationId))).sorted().prefix(2).joined(separator: ",")
    }

    var body: some View {
        rowsBody.task(id: prefetchKey) {
            for id in prefetchKey.split(separator: ",") { RouteStore.prefetch(destinationId: String(id)) }
        }
        .task(id: localProductsKey) { await loadLocalProducts() }
        // El dueño publicó, cambió u ocultó algo: Inicio y Buscar lo muestran sin reabrir la app.
        .onReceive(NotificationCenter.default.publisher(for: .fincasProductsChanged)) { _ in Task { await loadLocalProducts() } }
        .task(id: touristDestinationId) {
            if let id = touristDestinationId { await loadTouristPlaces(destinationId: id) }
            // Ya se sabe si hay lugares para la portada (evita el salto al abrir, 13 Dic 2026).
            if touristDestinationId != nil { touristChecked = true }
            // Fichas de la portada listas de antemano: la primera vez se abren al
            // instante, sin el esqueleto de carga (Keyla, 13 Dic 2026).
            for c in touristPlaces.prefix(6) { await TouristPlaceView.prefetch(c) }
        }
        // Sin destino turístico (otra ciudad): la cabecera de siempre.
        // Se espera un poco: los primeros negocios pueden llegar sin destino y la
        // cabecera corta aparecía un instante antes de la portada (prueba 13 Dic 2026).
        .onChange(of: local.count) { _, n in
            guard n > 0, touristDestinationId == nil else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                if touristDestinationId == nil { touristChecked = true }
            }
        }
        .task(id: touristDestinationId) { touristBusinessIds = await APIClient.shared.fetchTouristBusinesses() }
        .navigationDestination(item: $reserveTrip) { r in ServiceReserveView(route: r) }
    }

    /// Deslizar hacia abajo en Inicio recarga los lugares y la fila de
    /// Lugares turísticos (Keyla, 2 Dic 2026).
    private func pullToRefresh() async {
        await SpotsStore.shared.refresh(lat: origin.coordinate.latitude, lng: origin.coordinate.longitude, reason: "pull")
        if let id = touristDestinationId {
            await RouteStore.shared(forDestination: id).reloadNow()
            await loadTouristPlaces(destinationId: id)
        }
        await loadLocalProducts()
    }

    private var rowsBody: some View {
        GeometryReader { geo in
          ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // Encabezado verde del rediseño (Keyla, 1 Dic 2026): sin foto de portada.
                    Group {
                        // Prueba Océano (Keyla, 13 Dic 2026): los lugares turísticos son la cabecera.
                        // Mientras carga se muestra la portada vacía (mismo alto) para que la
                        // página no salte de la cabecera antigua a la nueva (prueba 13 Dic 2026).
                        if showsTouristCard {
                            // Cabecera clara: los lugares turísticos bajan a su propia
                            // sección, después de las categorías («Cabecera clara B», 14 Dic 2026).
                            LightHomeHeader(locationLabel: locationLabel, onTapLocation: tapLocationPill,
                                            destinationOptions: destinationOptions) { searchField }
                                .padding(.bottom, -8)  // 16 pt hasta las categorías (diseño 14 Dic 2026)
                        } else {
                            HomeHeader(topInset: 0, bleed: geo.safeAreaInsets.top,
                                       placeName: showingMyCity ? (cityResolver.city ?? "Tu ubicación") : (placeName ?? "Villa Rica"),
                                       slogan: showingMyCity ? nil : heroSlogan, locationLabel: locationLabel,
                                       onTapLocation: tapLocationPill,
                                       destinationOptions: destinationOptions) { searchField }
                        }
                    }
                        // Al subir, una franja tapa la hora para que el contenido no se lea debajo.
                        .onGeometryChange(for: Bool.self) { $0.frame(in: .global).minY < -140 } action: { pastHero = $0 }
                        .id("inicioTop")

                    if !query.isEmpty {
                        searchSection
                    } else {
                        if showsLocationPrompt {
                            locationPrompt.padding(.horizontal, Spacing.edge)
                        }
                        if let name = activeBuddyName {
                            buddyRow(name)
                        }
                        if cards.isEmpty {
                            emptyState
                        } else {
                            redesignedSections
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .refreshable { await pullToRefresh() }
            // La foto llega hasta arriba (detrás de la hora) dibujándose fuera del
            // ScrollView; la página misma queda bajo la hora, y la recarga no salta.
            .scrollClipDisabled()
            .overlay(alignment: .top) {
                Color.oceanoFondo
                    .frame(height: geo.safeAreaInsets.top)
                    .ignoresSafeArea(edges: .top)
                    .opacity(pastHero ? 1 : 0)
                    .animation(.easeInOut(duration: 0.25), value: pastHero)
                    .allowsHitTesting(false)
            }
            // El área segura que reserva ContentView para la barra flotante no
            // llega a este ScrollView (probado en el simulador: el último lugar
            // quedaba debajo), así que el Home reserva el alto de la barra aquí.
            .contentMargins(.bottom, 0, for: .scrollContent)
            // Tocar Inicio otra vez sube al principio, como Comunidad (Keyla, 24 Nov 2026).
            .onChange(of: reshuffleToken) { _, _ in
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo("inicioTop", anchor: .top) }
            }
            // Desde Conexiones («Para empezar una conversación…»): baja a Negocios.
            .onReceive(AppRouter.shared.$pendingInicioNegocios) { go in
                guard go else { return }
                AppRouter.shared.pendingInicioNegocios = false
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450)) // después del cambio de pestaña
                    withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo("inicioNegocios", anchor: UnitPoint(x: 0.5, y: 0.08)) } // ancla bajo la hora
                }
            }
          }
        }
        .background(Color.oceanoFondo)
        // Hora en blanco sobre la foto; en oscuro al bajar o al salir de Inicio (Keyla, 13 Dic 2026).
        .onAppear { setLightStatusBar(false) }  // cabecera clara: la hora siempre en oscuro
        // Al abrir Buscar o una lista, la hora pasa a oscura DESPUÉS de que entra la
        // pantalla: cambiarla en el mismo instante dejaba un cuadro blanco (prueba 13 Dic 2026).
        .onChange(of: showBuscar || listado != nil) { _, open in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                setLightStatusBar(false)
            }
        }
        // Entra y sale como una ventana, no desde abajo (Keyla, 5 Dic 2026).
        .slideCover(isPresented: $showBuscar) {
            BuscarView(categories: shortcutItems, touristPlaces: touristPlaces, businesses: local,
                       products: searchProducts,
                       onOpenCategory: { openListado($0) }, onOpenPlace: onOpenPlace,
                       onOpenProduct: { t in
                           openTile(t)
                       },
                       scope: buscarScope, allPlaces: allPlaces)
        }
        .background {
            // Segunda pantalla completa en otra vista (SwiftUI no deja dos en la misma).
            // Entra y sale como una ventana (Keyla, 5 Dic 2026).
            Color.clear.slideCover(item: $listado) { route in
                ListadoView(route: route,
                            places: route.title == "Negocios" && route.category == nil ? local : allPlaces,
                            onOpenPlace: onOpenPlace,
                            onOpenSearch: { cat in
                                buscarScope = cat
                                presentSlide { listado = nil }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { presentSlide { showBuscar = true } }
                            },
                            // El lugar entra encima de la lista, como desde Buscar (13 Dic 2026).
                            opensOnTop: true)
            }
        }
    }

    // ── Piezas ─────────────────────────────────────────────────────

    /// Portada: foto de Villa Rica de borde a borde, logo, perfil, título y
    /// el buscador montado sobre el borde inferior de la foto.
    private func hero(topInset: CGFloat, width: CGFloat) -> some View {
        let photoHeight: CGFloat = topInset + 190
        return ZStack(alignment: .bottom) {
            ZStack(alignment: .topLeading) {
                Group {
                    if let heroImageUrl {
                        CachedImage(urlString: heroImageUrl) { img in
                            img.resizable().scaledToFill()
                        } placeholder: { Color.brand }
                    } else {
                        Color.brand
                    }
                }
                // Ancho FIJO de la pantalla: con scaledToFill y maxWidth la foto
                // empujaba el buscador y el botón de perfil fuera del borde.
                .frame(width: width, height: photoHeight)
                .clipped()
                // Velo para que el texto blanco se lea sobre cualquier foto.
                .overlay(Color.black.opacity(0.28))
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Image("BuddyLogoWhite")
                            .resizable()
                            .scaledToFit()
                            .frame(height: 26)
                            .accessibilityLabel("Buddy")
                        Spacer()
                    }
                    Spacer(minLength: 0)
                    Text(placeName ?? "Descubre")
                        .font(.system(size: 40, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let heroSlogan, !heroSlogan.isEmpty {
                        Text(heroSlogan)
                            .font(.system(.callout).weight(.medium))
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(2)
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, Spacing.edge)
                .padding(.top, topInset + 4)
                .padding(.bottom, 46)
                .frame(width: width, height: photoHeight)
            }

            searchField
                .padding(.horizontal, Spacing.edge)
                .frame(width: width)
                .offset(y: 26)
        }
        .frame(width: width)
        .onGeometryChange(for: Bool.self) { $0.frame(in: .global).minY < -140 } action: { pastHero = $0 }
        .padding(.bottom, 26)
    }

    /// El buscador de Inicio abre la pantalla Buscar (rediseño, Keyla 1 Dic 2026).
    private var searchField: some View {
        Button { buscarScope = nil; presentSlide { showBuscar = true } } label: {
            HStack(spacing: 12) {
                // Una sola lupa: la del botón (diseño «Después»).
                Text("¿Qué quieres descubrir?")
                    .font(BT.body)
                    .foregroundStyle(Color.inkFaint)
                Spacer(minLength: 0)
                BuddyIcon(name: .buscar, size: 18, color: .white, duotone: false)
                    .frame(width: 44, height: 44)
                    .background(Color.verde700, in: Circle())
            }
            .padding(.leading, 20).padding(.trailing, 6)
            .frame(height: 56)  // versión final
            .background(Color.surface, in: Capsule())
            .contentShape(Capsule())
            .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("Buscar")
        .accessibilityHint("Abre la búsqueda de lugares, negocios y productos")
    }

    @ViewBuilder private var searchSection: some View {
        if searchResults.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sin resultados para \"\(query)\"")
                    .font(BT.headline)
                    .foregroundStyle(Color.ink)
                Text("Buscamos en lugares y en sus productos. Prueba con otra palabra, como café o miel.")
                    .font(BT.footnote)
                    .foregroundStyle(Color.inkMuted)
            }
            .padding(.horizontal, Spacing.edge)
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .top), GridItem(.flexible(), spacing: 12, alignment: .top)],
                      alignment: .leading, spacing: 16) {
                ForEach(searchResults) { card in
                    Button { onOpenPlace(card) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HomePlaceCard(card: card, large: false)
                            // Por qué aparece: el producto que coincide.
                            if let p = productHits[card.id.lowercased()]?.first {
                                Text("Tiene: " + p.name + (p.price.map { String(format: " · S/ %.2f", $0) } ?? ""))
                                    .font(BT.caption1).foregroundStyle(Color.brand).lineLimit(2)
                                    .padding(.horizontal, 4)
                            }
                        }
                    }
                    .buttonStyle(.pressable)
                }
            }
            .padding(.horizontal, Spacing.edge)
        }
    }

    private func buddyRow(_ name: String) -> some View {
        Button(action: onOpenBuddyChat) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tu buddy: \(name)")
                        .font(BT.headline)
                        .foregroundStyle(Color.ink)
                    Text(activeBuddyHasUnread ? "Tienes un mensaje nuevo" : "Abrir conversación")
                        .font(BT.caption1)
                        .foregroundStyle(Color.inkMuted)
                }
                Spacer()
                if activeBuddyHasUnread {
                    Circle().fill(Color.terracotta).frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.inkMuted)
                    .accessibilityHidden(true)
            }
            .padding(Spacing.md)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
        }
        .buttonStyle(.pressable)
        .padding(.horizontal, Spacing.edge)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Todavía no hay lugares cerca")
                .font(BT.headline)
                .foregroundStyle(Color.ink)
            Text("Cuando los negocios y lugares de la zona estén aprobados, aparecerán aquí.")
                .font(BT.footnote)
                .foregroundStyle(Color.inkMuted)
        }
        .padding(.horizontal, Spacing.edge)
    }

    /// Encabezado de sección. Con `icon`, una insignia cuadrada pale sage a la
    /// izquierda; la acción "ver todo" es un círculo con flecha (filas de
    /// categoría) o una cápsula "Ver todos" (Cerca de ti).
    private var localProductsKey: String { local.prefix(20).map(\.id).joined(separator: ",") + "#\(reshuffleToken)" }

    /// Lee los productos de los lugares de la zona (máx. 20 lugares, en paralelo).
    /// Los lugares sin negocio responden vacío. Si uno falla, se usan
    /// sus últimos productos guardados en el teléfono.
    private func loadLocalProducts() async {
        let spots = Array(local.prefix(20))
        guard !spots.isEmpty else { localProducts = []; localServices = []; transportTiles = []; searchProducts = []; return }
        // Los últimos productos guardados: se ven al instante, y se quedan si el servidor
        // de productos falla, en vez de esconder la sección (Keyla, 15 Dic 2026).
        let saved = LocalProductsCache.load()
        if localProducts.isEmpty && localServices.isEmpty {
            showProducts(spots, items: LocalProductsCache.merged(saved, fresh: [:]))
        }
        // nil = falló; lista vacía = el negocio no tiene productos.
        let fresh = await withTaskGroup(of: (String, [FincasProduct]?).self) { group in
            for c in spots {
                group.addTask {
                    let id = c.id.lowercased()
                    return (id, try? await APIClient.shared.fetchSpotProducts(spotId: id).items)
                }
            }
            var out: [String: [FincasProduct]] = [:]
            for await (id, items) in group { if let items { out[id] = items } }
            return out
        }
        guard !Task.isCancelled else { return }
        LocalProductsCache.save(LocalProductsCache.updated(saved, fresh: fresh))
        showProducts(spots, items: LocalProductsCache.merged(saved, fresh: fresh))
    }

    private func showProducts(_ spots: [APIPlaceCard], items: [String: [FincasProduct]]) {
        var pages: [String: (APIPlaceCard, [FincasProduct])] = [:]
        for c in spots { pages[c.id] = (c, items[c.id.lowercased()] ?? []) }
        localProducts = interleaved(spots, pages: pages) { !Self.isServiceCategory($0.category) }
        localServices = interleaved(spots, pages: pages) { Self.isServiceCategory($0.category) && !OfferUnits.isTransport($0.category) }
        transportTiles = Array(rotated(spots).filter { OfferUnits.isTransport($0.category) }
            .flatMap { c in LocalProductTile.tiles(card: c, items: pages[c.id]?.1 ?? []).sorted { ($0.pres?.price ?? 0) < ($1.pres?.price ?? 0) } }
            .prefix(20))
        let everything = spots.flatMap { c in LocalProductTile.tiles(card: c, items: pages[c.id]?.1 ?? []) }
        searchProducts = LocalProductTile.searchList(first: localProducts + localServices + transportTiles, all: everything)
    }

    /// Categorías cuyo catálogo son servicios, no cosas para llevar (Keyla, 28 Nov 2026).
    static func isServiceCategory(_ category: String?) -> Bool {
        guard let c = category?.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "es"))
        else { return false }
        return ["transport", "vehicul", "guia", "actividad", "recreat", "jardin", "hosped", "hotel", "hostal", "aloja"]
            .contains { c.contains($0) }
    }

    /// Una lista por tienda, en el orden de los lugares de la zona, intercaladas.
    private func interleaved(_ spots: [APIPlaceCard], pages: [String: (APIPlaceCard, [FincasProduct])],
                             include: (APIPlaceCard) -> Bool) -> [LocalProductTile] {
        // Tocar Inicio otra vez (reshuffleToken) vuelve a pedir los productos y
        // cambia el orden de tiendas y productos (Keyla, 23 Nov 2026).
        var perStore: [[LocalProductTile]] = []
        for c in rotated(spots) where include(c) {
            guard let (card, items) = pages[c.id] else { continue }
            let mine = LocalProductTile.tiles(card: card, items: items)
            if !mine.isEmpty { perStore.append(shuffled(mine)) }
        }
        // Intercaladas (Keyla, 23 Nov 2026): una de cada tienda por vuelta, para
        // que dos productos de la misma tienda no salgan seguidos.
        var tiles: [LocalProductTile] = []
        var round = 0
        while tiles.count < 20 {
            let batch = perStore.compactMap { round < $0.count ? $0[round] : nil }
            if batch.isEmpty { break }
            // Solo queda una tienda: sus demás productos saldrían seguidos, así
            // que la fila termina aquí (se ven todos en el panel de la tienda).
            if batch.count == 1, tiles.last?.card.id == batch[0].card.id { break }
            tiles += batch
            round += 1
        }
        return Array(tiles.prefix(20))
    }

    private func shuffled(_ tiles: [LocalProductTile]) -> [LocalProductTile] {
        tiles.sorted { a, b in
            var ha = Hasher(); ha.combine(a.id); ha.combine(reshuffleToken)
            var hb = Hasher(); hb.combine(b.id); hb.combine(reshuffleToken)
            return ha.finalize() < hb.finalize()
        }
    }

    // ── Inicio rediseñado (Keyla, 1 Dic 2026) ──────────────────────

    @ObservedObject private var cityResolver = UserCityResolver.shared
    @State private var showBuscar = false
    /// Categoría desde la que se abrió Buscar (Listado); nil = toda la zona.
    @State private var buscarScope: String?
    @State private var listado: ListadoRoute? = nil

    /// Todos los lugares de la zona sin repetir (turísticos primero).
    private var allPlaces: [APIPlaceCard] {
        var seen = Set<String>(); var out: [APIPlaceCard] = []
        for c in touristPlaces + local where seen.insert(c.id.lowercased()).inserted { out.append(c) }
        return out
    }

    /// Todo lo que lista lugares abre el mismo Listado (Keyla, 1 Dic 2026).
    private func openListado(_ category: String?) {
        if category == Self.nearbyRoute || category == nil {
            presentSlide { listado = ListadoRoute(title: "Negocios", subtitle: "Fincas, tostadurías y tiendas que puedes visitar.") }
        } else {
            presentSlide { listado = ListadoRoute(title: category!, subtitle: "Lugares de Villa Rica", category: category) }
        }
    }
    @State private var serviceFilter: String? = nil

    private var locationLabel: String {
        guard let me = LocationService.current?.userLocation else { return "Activa tu ubicación" }
        if userInVillaRica { return "Estás en Villa Rica" }
        cityResolver.resolve(me)
        return cityResolver.city.map { "Estás en \($0)" } ?? "Tu ubicación"
    }

    /// «Tu destino»: Villa Rica primero y elegido por defecto; si el usuario está en
    /// otra ciudad, su ciudad como segunda opción (Keyla, 2 Dic 2026).
    private var destinationOptions: [HomeDestinationOption] {
        guard let me = LocationService.current?.userLocation, !userInVillaRica else { return [] }
        cityResolver.resolve(me)
        let city = cityResolver.city ?? "Tu ubicación"
        let choice = originChoice
        return [
            HomeDestinationOption(id: "villarica", title: "Villa Rica", selected: !choice.useMyCity) {
                choice.useMyCity = false
            },
            HomeDestinationOption(id: "mine", title: "\(city) (tu ubicación)", selected: choice.useMyCity) {
                choice.useMyCity = true
            }
        ]
    }

    private func tapLocationPill() {
        // Sin ubicación: pedirla. Con ubicación: el Inicio ya es de Villa Rica.
        guard let loc = LocationService.current, loc.userLocation == nil else { return }
        switch loc.authorizationStatus {
        case .denied, .restricted:
            // Ya dijo que no: el sistema no vuelve a preguntar, así que se abren los Ajustes
            // de Buddy para activarla (Keyla, 13 Dic 2026: «Activa tu ubicación» no hacía nada).
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        case .authorizedWhenInUse, .authorizedAlways:
            loc.startTracking()
        default:
            loc.requestPermission()
        }
    }

    /// Accesos por categoría: solo categorías que tienen lugares, en el orden del diseño.
    @SavedSetting("inicio.lastShortcuts") private var lastShortcuts = ""
    private var savedShortcuts: [(name: String, icon: BuddyIconName)] {
        lastShortcuts.split(separator: ";").compactMap { pair in
            let p = pair.split(separator: "|", maxSplits: 1).map(String.init)
            guard p.count == 2, let ic = BuddyIconName(rawValue: p[1]) else { return nil }
            return (name: p[0], icon: ic)
        }
    }
    private func saveShortcuts(_ items: [(name: String, icon: BuddyIconName)]) {
        let v = items.map { "\($0.name)|\($0.icon.rawValue)" }.joined(separator: ";")
        if !v.isEmpty, v != lastShortcuts { lastShortcuts = v }
    }

    private var shortcutItems: [(name: String, icon: BuddyIconName)] {
        let order: [BuddyIconName] = [.miradores, .cataratas, .fincas, .tostadurias, .cafeterias, .hospedaje,
                                      .naturaleza, .restaurantes, .productos, .artesania, .transporte, .eventos]
        var byIcon: [BuddyIconName: String] = [:]
        for c in touristPlaces + local {
            guard let cat = c.category, let ic = CategoryIcon.buddyIcon(for: cat), byIcon[ic] == nil else { continue }
            byIcon[ic] = cat
        }
        return order.compactMap { ic in byIcon[ic].map { (name: $0, icon: ic) } }
    }

    /// «Transporte» tiene su propia sección, antes de Negocios (Keyla, 17 Dic 2026).
    private var transportServices: [LocalProductTile] { transportTiles }
    private var otherServices: [LocalProductTile] { localServices }

    private var serviceTypes: [String] {
        var seen = Set<String>(); var out: [String] = []
        for t in otherServices { if let c = t.card.category, !c.isEmpty, seen.insert(c).inserted { out.append(c) } }
        return out
    }

    private func setLightStatusBar(_ light: Bool) {
        _ = InicioStatusBar.tabWatcher
        InicioStatusBar.wantsLight = light
        InicioStatusBar.apply(light && AppRouter.shared.selectedTab == .inicio)
    }

    private struct FeedEntry { let key: String; let index: Int; let item: DiscoverFeedItem; let ratio: CGFloat }

    /// Una vuelta mezcla negocios, lugares, productos y servicios; al llegar al final
    /// llega otra vuelta en otro orden, así el feed no se termina.
    private func discoverFeed(more: [APIPlaceCard]) -> [FeedEntry] {
        // Todo mezclado y repartido parejo: nunca varios productos o lugares seguidos
        // (Keyla, 13 Dic 2026).
        func mixed(_ groups: [[DiscoverFeedItem]]) -> [DiscoverFeedItem] {
            let total = groups.reduce(0) { $0 + $1.count }
            var used = groups.map { _ in 0 }
            var out: [DiscoverFeedItem] = []
            for _ in 0..<total {
                // El grupo más atrasado respecto a su parte justa va primero.
                var best = -1; var bestLag = -Double.infinity
                for (g, items) in groups.enumerated() where used[g] < items.count {
                    let lag = Double(out.count + 1) * Double(items.count) / Double(total) - Double(used[g])
                    if lag > bestLag { bestLag = lag; best = g }
                }
                out.append(groups[best][used[best]]); used[best] += 1
            }
            return out
        }
        let groups: [[DiscoverFeedItem]] = [more.map { .place($0, tourist: false) },
                                            touristPlaces.map { .place($0, tourist: true) },
                                            localProducts.map { .tile($0) },
                                            (localServices + transportTiles).map { .tile($0) }]
        var base = mixed(groups)
        guard !base.isEmpty else { return [] }
        let ratios: [CGFloat] = [3/4, 4/5, 1, 1, 4/5, 3/4]
        var out: [FeedEntry] = []
        for page in 0..<feedPages {
            // Orden fijo por vuelta (semilla = número de vuelta): antes se barajaba en cada
            // redibujo y las fotos de abajo cambiaban mientras se deslizaba (Keyla, 13 Dic 2026).
            if page > 0 {
                var rng = SeededRNG(seed: UInt64(page) &* 0x9E3779B97F4A7C15)
                base = mixed(groups.map { $0.shuffled(using: &rng) })
            }
            for (i, it) in base.enumerated() {
                let idx = out.count
                let id: String
                switch it { case .place(let c, _): id = c.id; case .tile(let t): id = t.id }
                out.append(FeedEntry(key: "\(page)-\(i)-\(id)", index: idx, item: it, ratio: ratios[idx % ratios.count]))
            }
        }
        return out
    }

    private func discoverColumns(_ feed: [FeedEntry]) -> [[FeedEntry]] {
        var cols: [[FeedEntry]] = [[], []]; var h: [CGFloat] = [0, 0]
        for e in feed { let c = h[0] <= h[1] ? 0 : 1; cols[c].append(e); h[c] += 1 / e.ratio + 0.25 }
        return cols
    }

    private func openFeed(_ item: DiscoverFeedItem) {
        switch item {
        case .place(let c, _): onOpenPlace(c)
        case .tile(let t): openTile(t)
        }
    }

    /// La sección «Lugares turísticos» (y la cabecera clara) se muestran mientras cargan
    /// y cuando hay lugares; si no, queda la cabecera verde de la ciudad.
    private var showsTouristCard: Bool { !touristPlaces.isEmpty || (!touristChecked && !showingMyCity) }

    @ViewBuilder private var redesignedSections: some View {
        // Negocios muestra 4 de los cercanos, en orden que rota; los otros cercanos
        // pasan a «Descubre más negocios», que también rota (Keyla, 9 Dic 2026).
        let shownNearby = Array(rotated(nearby).prefix(4))
        let nearbyIds = Set(shownNearby.map(\.id))
        let more = rotated(local.filter { !nearbyIds.contains($0.id) })
        let shortcuts = shortcutItems
        if !firstVisitSeen {
            FirstVisitCard { withAnimation(.easeOut(duration: 0.25)) { firstVisitSeen = true } }
                .transition(.opacity)
        }
        if !touristChecked, !savedShortcuts.isEmpty {
            // La fila de la última vez, con sus íconos, mientras llega la red (Keyla, 13 Dic 2026).
            CategoryShortcutRow(items: savedShortcuts) { openListado($0) }
                .padding(.bottom, -26)
        } else if !touristChecked {
            // Mientras llegan los lugares turísticos: la fila en gris, del mismo alto.
            // Antes salía sin Miradores y luego todo se corría (prueba 13 Dic 2026).
            CategoryShortcutRow(items: [("Miradores", .miradores), ("Fincas", .fincas), ("Tostadurías", .tostadurias),
                                        ("Cafeterías", .cafeterias), ("Naturaleza", .naturaleza)]) { _ in }
                .redacted(reason: .placeholder)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .padding(.bottom, -26)
        } else if !shortcuts.isEmpty {
            // Mismas medidas que la versión original (Keyla, 13 Dic 2026).
            CategoryShortcutRow(items: shortcuts) { openListado($0) }
                .id(reshuffleToken)
                .onAppear { saveShortcuts(shortcuts) }
                .onChange(of: shortcuts.map(\.name)) { _, _ in saveShortcuts(shortcuts) }
                .padding(.bottom, -26)  // 32 pt hasta «VISITA» (Inicio · Versión final)
        }
        if showsTouristCard {
            VStack(alignment: .leading, spacing: 14) {
                // El título va fuera de la foto, como «Negocios» (Keyla, 15 Dic 2026).
                HomeSectionHeader(eyebrow: "Descubre", title: "Lugares turísticos",
                                  subtitle: "Miradores, cataratas, plazas y más")
                TouristHero(inCard: true, places: rotated(touristPlaces), kinds: touristBusinessIds,
                            locationLabel: locationLabel, onTapLocation: tapLocationPill,
                            onOpen: { onOpenPlace($0) }, onPhoto: { heroPhoto = $0 })
                    .id(reshuffleToken)
            }
            .padding(.top, 22)  // 20 pt bajo las categorías, que tienen -26 abajo (diseño 14 Dic 2026)
        }
        // Hoja blanca: negocios, servicios y más para descubrir.
        VStack(alignment: .leading, spacing: 28) {  // 28 entre secciones (diseño 14 Dic 2026)
            if !transportServices.isEmpty { transportSection }
            if !nearby.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    HomeSectionHeader(eyebrow: "Visita", title: "Negocios",
                                      subtitle: "Fincas, tostadurías y tiendas",
                                      onSeeAll: { openListado(Self.nearbyRoute) })
                        .id("inicioNegocios")
                    // Carrusel de tarjetas (Keyla, 12 Dic 2026), antes una lista.
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            // Orden que rota en cada toque de Inicio, como las otras filas:
                            // ningún negocio va siempre primero (Keyla, 9 Dic 2026).
                            ForEach(shownNearby) { card in
                                Button { onOpenPlace(card) } label: { DiscoverGridCard(card: card, boxed: true).frame(width: 176) }
                                    .buttonStyle(.pressable)
                            }
                        }
                        .padding(.horizontal, Spacing.edge)
                    }
                    .scrollIndicators(.hidden)
                    .id(reshuffleToken)
                }
            }
            if !otherServices.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    HomeSectionHeader(eyebrow: "Contrata", title: "Servicios locales",
                                      subtitle: "Guías, actividades, hospedaje y más")
                    let types = serviceTypes
                    if types.count > 1 {
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                ForEach(types, id: \.self) { t in
                                    FilterChip(title: t, category: t, selected: serviceFilter == t) {
                                        Haptic.select()
                                        serviceFilter = serviceFilter == t ? nil : t
                                    }
                                }
                            }
                            .padding(.horizontal, Spacing.edge)
                        }
                        .scrollIndicators(.hidden)
                        .id(reshuffleToken)
                    }
                    VStack(spacing: 10) {
                        ForEach(otherServices.filter { serviceFilter == nil || $0.card.category == serviceFilter }.prefix(4)) { t in
                            Button {
                                openTile(t)
                            } label: { ServiceRow(tile: t) }
                            .buttonStyle(.pressable)
                            // Sin Guardar en la tarjeta: se guarda desde el detalle (Keyla, 2 Dic 2026).
                        }
                    }
                    .padding(.horizontal, Spacing.edge)
                }
            }
        }
        // 28 pt bajo la tarjeta de lugares turísticos (24 del VStack + 4), o 30 bajo las categorías.
        .padding(.top, showsTouristCard ? 4 : 32)
        .padding(.bottom, 0)  // menos aire antes de Productos (Keyla, 13 Dic 2026)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Productos locales: los productos de los negocios, sobre verde (textos de Keyla, 1 Dic 2026).
        if !localProducts.isEmpty {
            VStack(alignment: .leading, spacing: 24) {  // más aire entre el título y la foto (Keyla, 15 Dic 2026)
            // El título va fuera de la foto, como «Lugares turísticos» (Keyla, 15 Dic 2026).
            HomeSectionHeader(eyebrow: "Compra", title: "Productos locales",
                              subtitle: "Directo de quien lo produce, a su precio real")
            VStack(alignment: .leading, spacing: 16) {
                ScrollView(.horizontal) {
                    // No es Lazy (máx. 20 tarjetas): así el alto es el de la tarjeta más alta
                    // y no cambia al deslizar, aunque unos nombres ocupen dos líneas.
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(localProducts) { t in
                            Button {
                                openTile(t)
                            } label: { SourceProductCard(tile: t) }
                            .buttonStyle(.pressable)
                            .accessibilityHint("Abre \(t.card.name)")
                            // Sin Guardar en la tarjeta: se guarda desde el detalle (Keyla, 2 Dic 2026).
                        }
                    }
                    .scrollTargetLayout()
                }
                // Al soltar, una tarjeta queda siempre entera en el margen izquierdo, y la
                // última en el derecho: ninguna se queda a medias (Keyla, 15 Dic 2026).
                .contentMargins(.horizontal, Spacing.edge, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
                .id(reshuffleToken)
            }
            // 32 = el radio de la caja: la tarjeta que asoma no se sale de la curva.
            .padding(.top, 32)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Foto de la laguna con velo Océano, caja con esquinas redondeadas (13 Dic 2026).
            .background {
                PhotoBackground(imageName: "FondoLaguna", urlString: heroPhoto, top: 0.68, mid: 0.55, bottom: 0.78, midLocation: 0.45, tint: Color(hex: "112A25"))
                    .clipShape(RoundedRectangle(cornerRadius: 32))
                    .allowsHitTesting(false)
            }
            }
            .padding(.top, 6)  // 30 pt antes de Productos (diseño 14 Dic 2026)
        }
        // «Descubre un poco más»: feed infinito de dos columnas con lugares, negocios,
        // productos y servicios (Keyla, 13 Dic 2026).
        let feed = discoverFeed(more: more)
        if !feed.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HomeSectionHeader(eyebrow: "Explora", title: "Descubre un poco más",
                                  subtitle: "Lugares, negocios, productos y servicios")
                let cols = discoverColumns(feed)
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<2, id: \.self) { c in
                        LazyVStack(spacing: 16) {
                            ForEach(cols[c], id: \.key) { e in
                                Button { openFeed(e.item) } label: { DiscoverFeedTile(item: e.item, ratio: e.ratio) }
                                    .buttonStyle(.pressable)
                                    .onAppear { if e.index >= feed.count - 4 && feedPages < 30 { feedPages += 1 } }
                            }
                        }
                    }
                }
                .padding(.horizontal, Spacing.edge)
            }
            .padding(.top, 6)  // 30 pt antes de Descubre (diseño 14 Dic 2026)
        }
        Color.clear.frame(height: 120)
    }

    /// Tablero «Inicio · Transporte primero» (17 Dic 2026). La tarjeta de la próxima salida
    /// (Lima → Villa Rica) espera a que existan salidas y asientos: no se muestran datos inventados.
    private var transportSection: some View {
        let main = TransportRoutes.main(transportServices, inVillaRica: userInVillaRica)
        let tiles = transportServices.filter { $0.id != main?.id }
        let stores = Set(transportServices.map(\.card.id))
        let subtitle: String = {
            if let main, let r = TransportRoutes.route(main.product.name) {
                return "Salidas desde \(r.from) · con \(readableBusinessName(main.card.name))"
            }
            return stores.count == 1 ? "Tours y viajes con \(readableBusinessName(transportServices[0].card.name))" : "Tours y viajes con conductor"
        }()
        return VStack(alignment: .leading, spacing: 14) {
            HomeSectionHeader(eyebrow: "Contrata", title: "Transporte", subtitle: subtitle,
                              onSeeAll: { openListado(transportServices[0].card.category) })
            if let main {
                TransportRouteCard(tile: main) { planTrip(main) }
                    .padding(.horizontal, Spacing.edge)
            }
            if !tiles.isEmpty {
            // «Tours en auto» con los asientos, como el tablero (Keyla, 17 Dic 2026).
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(main == nil ? "Tours y viajes" : "Tours en auto").font(.system(size: 17, weight: .heavy)).foregroundStyle(Color.verde900)
                if let seats = TransportCard.seatsLine(tiles) {
                    Text(seats).font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                }
            }
            .padding(.horizontal, Spacing.edge).padding(.top, 8)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(tiles) { t in
                        Button { openTile(t) } label: { TransportCard(tile: t, showsBusiness: stores.count > 1) }
                            .buttonStyle(.pressable)
                            .accessibilityHint("Abre el detalle para reservar")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)  // todas del alto de la más alta
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, Spacing.edge, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .id(reshuffleToken)
            }
        }
    }

    private var productsRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            rowHeader("Productos locales", subtitle: "De los negocios de Villa Rica", category: nil,
                      icon: CategoryIcon.symbol(for: "Productos locales"))
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(localProducts) { t in
                        Button {
                            openTile(t)
                        } label: {
                            ProductCardFace(product: t.product, pres: t.pres, side: 114)
                        }
                        .buttonStyle(.pressable)
                        .accessibilityHint("Abre \(t.card.name)")
                    }
                }
                .padding(.horizontal, Spacing.edge)
            }
            .scrollIndicators(.hidden)
            .id(reshuffleToken)
        }
    }

    private var servicesRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            rowHeader("Servicios locales", subtitle: "Transporte, actividades y estadías", category: nil,
                      icon: "car")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(localServices) { t in
                        Button {
                            openTile(t)
                        } label: {
                            ProductCardFace(product: t.product, pres: t.pres, side: 114)
                        }
                        .buttonStyle(.pressable)
                        .accessibilityHint("Abre \(t.card.name)")
                    }
                }
                .padding(.horizontal, Spacing.edge)
            }
            .scrollIndicators(.hidden)
            .id(reshuffleToken)
        }
    }

    private func rowHeader(_ title: String, subtitle: String? = nil, category: String?,
                           icon: String? = nil, capsuleAction: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if let icon {
                // Ícono propio de Buddy cuando existe (Iconografía v2, 1 Dic 2026).
                GlyphIcon(symbol: icon, size: 24)
                    .frame(width: 40, height: 40)
                    .background(Color.salvia50, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(.title3).weight(.bold))
                    .foregroundStyle(Color.brand)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(BT.footnote)
                        .foregroundStyle(Color.inkMuted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let category {
                if capsuleAction {
                    Button { onOpenCategory(category) } label: {
                        HStack(spacing: 4) {
                            Text("Ver todos")
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                        }
                        .font(BT.footnoteBold)
                        .foregroundStyle(Color.brand)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(Color.sageTint, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                } else {
                    Button { onOpenCategory(category) } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.brand)
                            .frame(width: 36, height: 36)
                            .background(Color.sageTint, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .accessibilityLabel("Ver todo: \(title)")
                }
            }
        }
        .padding(.horizontal, Spacing.edge)
    }

    private func row(title: String, subtitle: String? = nil, items: [APIPlaceCard], large: Bool, category: String?,
                     icon: String? = nil, capsuleAction: Bool = false, tall: Bool = false, showsDistance: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            rowHeader(title, subtitle: subtitle, category: category, icon: icon, capsuleAction: capsuleAction)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: icon == nil ? 12 : 8) {
                    ForEach(items) { card in
                        Button { onOpenPlace(card) } label: {
                            // En filas de categoría (las que tienen ícono) no se
                            // repite la categoría en cada tarjeta.
                            HomePlaceCard(card: card, large: large, showsCategory: icon == nil, tall: tall, showsDistance: showsDistance)
                        }
                        .buttonStyle(.pressable)
                    }
                }
                .padding(.horizontal, Spacing.edge)
            }
            .scrollIndicators(.hidden)
        }
    }
}

/// Tarjeta con foto primero. Etiqueta factual (categoría) en blanco con texto
/// gris; nombre en tinta; distancia solo en km (sin tiempos inventados).
struct HomePlaceCard: View {
    let card: APIPlaceCard
    let large: Bool
    /// En una fila de categoría la categoría ya está en el título de la
    /// sección: la tarjeta muestra solo el nombre (Keyla, 19 Nov 2026).
    var showsCategory: Bool = true
    /// Ciudad del lugar con un pin, bajo la categoría (Negocio > Ubicaciones).
    var city: String? = nil
    /// Foto vertical 4:5 aunque muestre la categoría ("Más para descubrir",
    /// Keyla 23 Nov 2026: "más alargado").
    var tall: Bool = false
    /// Distancia también en tarjetas altas: "Cerca de ti" (Keyla, 24 Nov 2026).
    var showsDistance: Bool = false
    /// Ancho propio para filas más compactas (perfil, Keyla 25 Nov 2026); misma forma 4:5.
    var widthOverride: CGFloat? = nil
    /// Foto local aún sin subir (vista previa al agregar una ubicación; Keyla, 26 Nov 2026).
    var localImage: UIImage? = nil

    /// Filas de categoría: foto vertical 4:5, más angosta y con esquinas más
    /// chicas (Keyla, 20 Nov 2026). Las demás filas siguen en 4:3.
    /// Mismas medidas para todas las tarjetas de lugar de la app: las de
    /// "Cerca de ti" (150, foto 4:5) (Keyla, 25 Nov 2026). Solo la grande cambia.
    private var portrait: Bool { !large }
    private var width: CGFloat { widthOverride ?? (large ? 264 : (portrait ? 150 : 168)) }
    private var height: CGFloat { portrait ? width * 5 / 4 : width * 3 / 4 }
    /// Mismo radio en todas las tarjetas de lugar, menos curvo (Keyla, 20 Nov 2026).
    private var corner: CGFloat { 10 }

    private var distanceText: String? { Self.realDistance(card) }

    @State private var page = 0
    /// Portada primero y luego las fotos de la comunidad, sin repetir.
    private var photoUrls: [String] {
        var out: [String] = []
        for u in [card.coverUrl].compactMap({ $0 }) + (card.coverUrls ?? []) where !u.isEmpty && !out.contains(u) {
            out.append(u)
        }
        return out
    }

    /// Distancia desde la ubicación REAL del usuario ("A 796 m"); nil sin ubicación.
    /// La usan todas las tarjetas de Inicio (también las del rediseño).
    static func realDistance(_ card: APIPlaceCard) -> String? {
        // Solo con la ubicación real del usuario (Keyla, 29 Nov 2026): sin ubicación
        // no hay chip; nunca se muestra la distancia medida desde el centro.
        guard let u = LocationService.current?.userLocation, let la = card.lat, let lo = card.lng else { return nil }
        let m = Int(u.distance(from: CLLocation(latitude: la, longitude: lo)))
        if m < 1000 { return "A \(m) m" }
        let km = Double(m) / 1000
        return "A " + km.formatted(.number.precision(.fractionLength(1))) + " km"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let localImage {
                    Image(uiImage: localImage).resizable().scaledToFill()
                } else if photoUrls.count > 1 {
                    // Las fotos de quienes lo recomiendan se ven aquí, deslizando
                    // la tarjeta; la oficial va primero (Keyla, 2 Dic 2026).
                    TabView(selection: $page) {
                        ForEach(Array(photoUrls.enumerated()), id: \.offset) { i, url in
                            CachedImage(urlString: url) { img in
                                img.resizable().scaledToFill()
                            }
                            .frame(width: width, height: height)
                            .clipped()
                            .tag(i)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                } else {
                    CachedImage(urlString: card.coverUrl) { img in
                        img.resizable().scaledToFill()
                    }
                }
            }
            .frame(width: width, height: height)
            .clipped()
            .overlay(alignment: .bottom) {
                if localImage == nil, photoUrls.count > 1 {
                    HStack(spacing: 5) {
                        ForEach(0..<min(photoUrls.count, 6), id: \.self) { i in
                            Circle().fill(.white.opacity(i == min(page, 5) ? 1 : 0.55))
                                .frame(width: 6, height: 6)
                        }
                    }
                    .padding(.horizontal, 7).padding(.vertical, 5)
                    .background(.black.opacity(0.25), in: Capsule())
                    .padding(.bottom, 8)
                    .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .topLeading) {
                // Entrega aquí desde otro lugar: el mismo chip, sin distancia.
                if card.delivers == true {
                    Text("A domicilio")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.surface, in: Capsule())
                        .padding(10)
                // Distancia solo en "Cerca de ti" (las tarjetas grandes).
                } else if large || showsDistance, let d = distanceText {
                    // Etiqueta del rediseño (Keyla, 1 Dic 2026).
                    DistanceTag(text: d.replacingOccurrences(of: "A ", with: ""))
                        .padding(10)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(readableBusinessName(card.name))
                    .font(BT.headline)
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if showsCategory, let cat = card.category, !cat.isEmpty {
                    HStack(spacing: 6) {
                        CategoryGlyph(category: cat, size: 16, color: .inkMuted)
                        Text(cat)
                            .font(BT.caption1)
                            .foregroundStyle(Color.inkMuted)
                            .lineLimit(1)
                    }
                }
                if let city, !city.isEmpty {
                    HStack(spacing: 6) {
                        // El pin de ubicación de siempre (Keyla, 26 Nov 2026).
                        LocationPin(size: 12).frame(width: 16).accessibilityHidden(true)
                        Text(city).font(BT.caption1).foregroundStyle(Color.inkMuted).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(width: width, alignment: .leading)
        }
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: corner))
        .shadow(color: .black.opacity(0.04), radius: 6, y: 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("placeCard")   // para las pruebas de fluidez
    }
}

/// "Ver todo" de una categoría: lista vertical con las mismas tarjetas.
struct HomeCategoryListView: View {
    let name: String
    let cards: [APIPlaceCard]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 18) {
                ForEach(cards) { card in
                    NavigationLink(value: card) {
                        HomePlaceCard(card: card, large: false)
                    }
                    .buttonStyle(.pressable)
                }
            }
            .padding(Spacing.edge)
        }
        .background(Color.canvas)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.large)
    }
}

/// Esqueleto del Home en filas: la misma silueta que el estado cargado
/// (título, fila grande, fila de categorías) para que no salte al llegar.
struct HomeRowsSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 6).frame(width: 160, height: 28)
                RoundedRectangle(cornerRadius: 4).frame(width: 200, height: 14)
            }
            .padding(.horizontal, Spacing.edge)
            ForEach(0..<2, id: \.self) { i in
                VStack(alignment: .leading, spacing: 10) {
                    RoundedRectangle(cornerRadius: 4).frame(width: 120, height: 18)
                        .padding(.horizontal, Spacing.edge)
                    HStack(spacing: 12) {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 10)
                                .frame(width: i == 0 ? 264 : 168, height: i == 0 ? 198 : 126)
                        }
                    }
                    .padding(.horizontal, Spacing.edge)
                }
            }
        }
        .foregroundStyle(Color.groupedBg)
        .padding(.top, Spacing.sm)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .accessibilityLabel("Cargando lugares")
    }
}

// MARK: – ICONOS DE CATEGORÍA
// Un solo sistema (19 Nov 2026): SF Symbols de contorno, mismo peso y mismo
// tamaño óptico, forest sobre pale sage en un círculo de 44 pt. Ningún pin
// genérico: cada símbolo dice qué ES el lugar. Mapa central: CategoryIcon.

enum CategoryIcon {
    /// Símbolo para un nombre de categoría (de la base o de Catálogo V1.0).
    /// El orden importa: "Fincas cafetaleras" y "Tostadurías" se resuelven
    /// antes que "Café".
    static func symbol(for category: String) -> String {
        let n = category.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "es"))
        let rules: [(keys: [String], symbol: String)] = [
            (["finca"], "tree"),
            (["tostad"], "flame"),
            (["cafe"], "cup.and.saucer"),
            (["restaur", "comida"], "fork.knife"),
            (["hosped", "aloja", "hotel", "hostal"], "bed.double"),
            (["tienda", "producto"], "bag"),
            (["transport", "taxi", "alquiler", "vehicul"], "car"),
            (["actividad", "guia", "tour", "aventura"], "figure.hiking"),
            (["natur", "lago", "laguna", "catarat", "mirador", "sendero"], "leaf"),
            (["recreat", "jardin", "parque"], "sun.max"),
            (["industria", "maquin"], "gearshape"),
            (["alquiler"], "key"),
            (["evento", "festiv"], "calendar"),
            (["cultur", "artes", "plaza", "comunidad", "museo"], "building.columns"),
        ]
        return rules.first { r in r.keys.contains { n.contains($0) } }?.symbol ?? "ellipsis"
    }

    /// Ícono propio de Buddy (Iconografía v2, Keyla 1 Dic 2026) para una categoría.
    /// nil = aún no tiene dibujo: se usa el SF Symbol de `symbol(for:)`.
    static func buddyIcon(for category: String) -> BuddyIconName? {
        let n = category.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "es"))
        let rules: [(keys: [String], icon: BuddyIconName)] = [
            (["finca"], .fincas),
            (["tostad"], .tostadurias),
            (["cafe"], .cafeterias),
            (["restaur", "comida"], .restaurantes),
            (["hosped", "aloja", "hotel", "hostal"], .hospedaje),
            (["tienda", "producto"], .productos),
            (["transport", "taxi", "vehicul"], .transporte),
            (["catarat"], .cataratas),
            (["mirador"], .miradores),
            (["natur", "lago", "laguna", "sendero"], .naturaleza),
            (["evento", "festiv"], .eventos),
            (["artesan"], .artesania),
        ]
        return rules.first { r in r.keys.contains { n.contains($0) } }?.icon
    }

    /// Igual, a partir de un SF Symbol ya elegido (pines que guardan solo el símbolo).
    static func buddyIcon(forSymbol symbol: String) -> BuddyIconName? {
        switch symbol {
        case "tree": return .fincas
        case "flame": return .tostadurias
        case "cup.and.saucer": return .cafeterias
        case "fork.knife": return .restaurantes
        case "bed.double": return .hospedaje
        case "bag": return .productos
        case "car": return .transporte
        case "leaf": return .naturaleza
        case "calendar": return .eventos
        default: return nil
        }
    }
}

/// Insignia de categoría: círculo pale sage de 44 pt con el símbolo en forest.
/// Decorativa para VoiceOver: el botón que la contiene lleva la etiqueta.
struct CategoryIconBadge: View {
    let category: String
    var diameter: CGFloat = 44

    var body: some View {
        // Íconos propios de Buddy sobre salvia 50 (Keyla, 1 Dic 2026).
        CategoryGlyph(category: category, size: diameter * 0.55)
            .frame(width: diameter, height: diameter)
            .background(Color.salvia50, in: Circle())
            .accessibilityHidden(true)
    }
}

/// Pin de ubicación en gota (el de los mapas): SF Symbols no trae esta forma
/// rellena con hueco, así que se dibuja. Se rellena con eoFill para el hueco.
struct LocationPinShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width, h = rect.height
        let r = w / 2
        let center = CGPoint(x: rect.midX, y: rect.minY + r)
        // Gota: arco superior y dos tangentes hasta la punta inferior.
        p.move(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.addCurve(to: CGPoint(x: rect.minX, y: center.y),
                   control1: CGPoint(x: rect.midX - w * 0.18, y: rect.maxY - h * 0.2),
                   control2: CGPoint(x: rect.minX, y: center.y + r * 0.75))
        p.addArc(center: center, radius: r, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addCurve(to: CGPoint(x: rect.midX, y: rect.maxY),
                   control1: CGPoint(x: rect.maxX, y: center.y + r * 0.75),
                   control2: CGPoint(x: rect.midX + w * 0.18, y: rect.maxY - h * 0.2))
        p.closeSubpath()
        // Hueco central.
        p.addEllipse(in: CGRect(x: center.x - r * 0.42, y: center.y - r * 0.42, width: r * 0.84, height: r * 0.84))
        return p
    }
}

/// Icono de ubicación de toda la app: el mismo pin de "Cerca de ti" en Inicio
/// (Keyla, 19 Nov 2026: "use the same icon in all the app"). Toma el color de
/// `.foregroundStyle`; `size` es la altura (ancho 11:14).
struct LocationPin: View {
    var size: CGFloat = 14
    /// Forest green por defecto (revisión de paleta, 19 Nov 2026). Blanco solo
    /// sobre fondos de color, como el pin naranja del mapa (Keyla, 2 Dic 2026).
    var color: Color = .brand
    var body: some View {
        LocationPinShape()
            .fill(color, style: FillStyle(eoFill: true))
            .frame(width: size * 11 / 14, height: size)
            .accessibilityHidden(true)
    }
}

/// SF Symbol, salvo los pines de ubicación, que usan siempre `LocationPin`.
struct AppIcon: View {
    let name: String
    var size: CGFloat = 15
    var body: some View {
        if name.hasPrefix("mappin") {
            LocationPin(size: size * 1.15)
        } else {
            Image(systemName: name).font(.system(size: size, weight: .semibold))
        }
    }
}

/// Páginas del visor de publicaciones seguidas (probado en StoryPagesTests):
/// una por foto, en orden; una publicación sin fotos ocupa una página (su portada).
enum StoryPages {
    static func make(counts: [Int], url: (Int, Int) -> String?) -> [StoryViewerSheet.Page] {
        var out: [StoryViewerSheet.Page] = []
        for (j, n) in counts.enumerated() {
            if n == 0 { out.append(.init(j: j, p: 0, url: url(j, 0))) }
            else { for p in 0..<n { out.append(.init(j: j, p: p, url: url(j, p))) } }
        }
        return out
    }
}


/// «Seguir» en el visor oscuro: borde blanco, sin fondo (diseño «Foto completa»).
struct ViewerFollowButton: View {
    let travelerId: String
    @ObservedObject private var store = FollowStore.shared
    var body: some View {
        let on = store.isFollowing(travelerId)
        Button { Haptic.select(); Task { await store.toggle(travelerId) } } label: {
            Text(on ? "Siguiendo" : "Seguir").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 14).frame(height: 34)
                .background(on ? Color.white.opacity(0.18) : .clear, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Siguiendo. Toca para dejar de seguir" : "Seguir")
        .task { if !store.loaded { await store.load() } }
    }
}

/// Generador con semilla (SplitMix64): el mismo orden cada vez para la misma semilla.
struct SeededRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}


/// Los lugares de la portada de Inicio guardados en el teléfono, con sus fotos
/// ya bajadas: al abrir la app se muestran de inmediato (Keyla, 13 Dic 2026).
enum HeroPlacesCache {
    private static var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("inicio_hero_places.json")
    }
    static func load() -> [APIPlaceCard] {
        guard let d = try? Data(contentsOf: file), let list = try? JSONDecoder().decode([APIPlaceCard].self, from: d) else { return [] }
        // Las fotos pasan a memoria ya: la primera se dibuja sin esperar al disco.
        for c in list.prefix(6) { if let s = c.coverUrl, let u = URL(string: s) { Task.detached(priority: .userInitiated) { _ = await ImageCache.shared.load(u) } } }
        return list
    }
    static func save(_ list: [APIPlaceCard]) {
        guard !list.isEmpty, let d = try? JSONEncoder().encode(list) else { return }
        try? d.write(to: file, options: .atomic)
        // Bajar ahora las fotos para la próxima vez.
        for c in list { if let s = c.coverUrl, let u = URL(string: s) { Task.detached(priority: .utility) { _ = await ImageCache.shared.load(u) } } }
    }
}

/// Últimos productos de cada lugar de Inicio, guardados en el teléfono (Keyla, 15 Dic 2026).
/// Son datos públicos, no de una persona. Se usan hasta 7 días: después, un precio
/// viejo haría más daño que no mostrar el producto.
enum LocalProductsCache {
    struct Entry: Codable { let at: Date; let items: [FincasProduct] }
    static let maxAge: TimeInterval = 7 * 24 * 3600

    private static var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("inicio_products.json")
    }
    static func load() -> [String: Entry] {
        guard let d = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: d)) ?? [:]
    }
    static func save(_ all: [String: Entry]) {
        guard let d = try? JSONEncoder().encode(all) else { return }
        try? d.write(to: file, options: .atomic)
    }
    /// Lo que respondió el servidor reemplaza lo guardado, también si vino vacío;
    /// lo que falló se queda con su fecha original. Lo vencido se descarta.
    static func updated(_ saved: [String: Entry], fresh: [String: [FincasProduct]], now: Date = Date()) -> [String: Entry] {
        var all = saved.filter { now.timeIntervalSince($0.value.at) < maxAge }
        for (id, items) in fresh { all[id] = Entry(at: now, items: items) }
        return all
    }
    static func merged(_ saved: [String: Entry], fresh: [String: [FincasProduct]], now: Date = Date()) -> [String: [FincasProduct]] {
        updated(saved, fresh: fresh, now: now).mapValues(\.items)
    }
}
