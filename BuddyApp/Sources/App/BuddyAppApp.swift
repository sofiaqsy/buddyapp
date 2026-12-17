import SwiftUI
import GoogleSignIn

@main
struct BuddyAppApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var locationService = LocationService()
    @StateObject private var routeStore      = RouteStore()
    @StateObject private var authState       = AuthState()
    @StateObject private var router          = AppRouter.shared

    init() {
        UITabBar.appearance().isHidden = true
        GoogleMapsConfig.start()
        // Toca el cronómetro acá para que su cero sea el arranque de verdad y
        // no la primera vez que alguien lo consulta.
        _ = Cronometro.arranque
        // Conexión con buddy-core abierta desde ya: el primer viaje de red del
        // Home ya no paga los handshakes.
        APIClient.shared.precalentar()
        dlog("🚀 [AppLaunch] ─────────────────────────────────────")
        dlog("🚀 [AppLaunch] TravelerService.hasSession=\(TravelerService.shared.hasSession)")
        dlog("🚀 [AppLaunch] travelerId=\(TravelerService.shared.travelerId?.prefix(8) ?? "NIL")")
        dlog("🚀 [AppLaunch] travelerStatus=\(TravelerService.shared.status)")
        dlog("🚀 [AppLaunch] AuthService.isLoggedIn=\(AuthService.shared.isLoggedIn)")
        dlog("🚀 [AppLaunch] Session.hasSession=\(Session.hasSession)")
        dlog("🚀 [AppLaunch] ─────────────────────────────────────")
    }

    @State private var joinInvite: JoinInvite? = nil

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(locationService)
                .environmentObject(routeStore)
                .environmentObject(authState)
                .environmentObject(router)
                .onAppear {
                    if authState.isLoggedIn {
                        appDelegate.requestPushPermission()
                    } else if Session.hasSession {
                        // Guest with existing session: request permission and re-register
                        // any stored token that may not have been sent to the server yet.
                        appDelegate.requestPushPermission()
                        if let stored = UserDefaults.standard.string(forKey: "apns_device_token") {
                            Task { await PushService.shared.registerToken(stored) }
                        }
                    }
                }
                // Validación en background: si el token almacenado ya no es válido,
                // AuthState lo marca y la UI transiciona a estado anónimo.
                .task { await authState.validate() }
                .onAppear { PerfLog.ms("primera-pantalla", since: Cronometro.arranque); Telemetry.start() }
                // Tocar fuera de un campo de texto cierra el teclado, en toda la app.
                .onAppear { DispatchQueue.main.async { KeyboardDismisser.install() } }
                // Ventanas nuevas (al volver a la app): se vuelve a revisar, sin duplicar.
                .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in
                    KeyboardDismisser.install()
                }
                // Enlace de invitación a un negocio (Keyla, 24 Nov 2026). Los demás
                // enlaces (Google) siguen yendo a su manejador.
                .onOpenURL { url in
                    if let invite = JoinInvite.from(url) { joinInvite = invite }
                    else { _ = GIDSignIn.sharedInstance.handle(url) }
                }
                .fullScreenCover(item: $joinInvite) { invite in
                    JoinBusinessView(invite: invite) { joinInvite = nil }
                }
                .tint(Color.brand)
                .preferredColorScheme(.light)
                // Siempre el tamaño de texto del diseño, aunque el teléfono lo tenga más grande
                // (Keyla, 2 Dic 2026). Las pantallas con su propio tope ya no crecen.
                .dynamicTypeSize(.large)
                .animation(.easeInOut(duration: 0.3), value: authState.isLoggedIn)
        }
    }
}

// MARK: – Auth State

/// Observable centralizado de la sesión y las capacidades del Traveler.
/// RootView nunca se oculta — solo cambia lo que puede hacer el Traveler.
///
/// Modelo de estados:
///   isLoggedIn = false, travelerStatus = nil   → sin sesión (primera apertura)
///   isLoggedIn = false, travelerStatus = "guest"  → Guest Traveler (tiene sesión, sin identidad)
///   isLoggedIn = true,  travelerStatus = "verified" → Traveler verificado
///
/// Durante la transición al modelo Traveler-first, isLoggedIn sigue mapeando a
/// "tiene identidad verificada" para que el resto de la app no necesite cambios.
final class AuthState: ObservableObject {

    // MARK: – Estado base

    /// true = Traveler verificado (phone/Apple). false = Guest o sin sesión.
    /// Inicializado desde el token almacenado para evitar flash en returning users.
    @Published var isLoggedIn: Bool = AuthService.shared.isLoggedIn
    /// Cuenta verificada cuya sesión expiró: se muestra el login, no un guest nuevo.
    @Published var sessionNeedsReauth = TravelerService.shared.needsReauth

    /// Estado del Traveler. nil = aún no se ha creado sesión de Traveler.
    /// "guest" = tiene sesión pero sin identidad verificada.
    /// "verified" = identidad confirmada.
    @Published var travelerStatus: String? = TravelerService.shared.hasSession
        ? TravelerService.shared.status
        : nil

    /// true durante validación de red en background.
    @Published var isValidating: Bool = false

    // MARK: – Capacidades

    /// Puede explorar home, destinos, feed — siempre true.
    var canBrowse:       Bool { true }
    /// Pedir ayuda, crear trips, chatear, crear momentos — todos los Travelers (guest + verified).
    /// La sesión guest se crea lazily en el primer POST via APIClient/TravelerService.
    var canRequestHelp:  Bool { true }
    var canChat:         Bool { true }
    var canManageTrip:   Bool { true }
    var canCreateMoment: Bool { true }
    /// Publicar momentos, compartir álbumes, sync multi-device — solo Verified.
    var canPublish:      Bool { isLoggedIn }
    var canSync:         Bool { isLoggedIn }
    /// Solicitar ser buddy — solo Verified.
    var canBecomeBuddy:  Bool { isLoggedIn }

    var isGuest: Bool { travelerStatus == "guest" }

    private var sessionCancellable:        Any?
    private var logoutCancellable:         Any?
    private var travelerCreatedCancellable: Any?

    init() {
        sessionCancellable = NotificationCenter.default.addObserver(
            forName: .sessionExpired, object: nil, queue: .main
        ) { [weak self] _ in
            let reauth = TravelerService.shared.needsReauth
            dlog(reauth ? "🔒 sessionExpired — cuenta verificada, se pide login" : "🔒 sessionExpired — modo guest")
            self?.isLoggedIn = false
            if reauth { self?.sessionNeedsReauth = true }
        }

        logoutCancellable = NotificationCenter.default.addObserver(
            forName: .userDidLogOut, object: nil, queue: .main
        ) { [weak self] _ in
            dlog("👋 userDidLogOut")
            self?.isLoggedIn = false
            // Guest Traveler session persists across logout — datos conservados
        }

        travelerCreatedCancellable = NotificationCenter.default.addObserver(
            forName: .travelerSessionCreated, object: nil, queue: .main
        ) { [weak self] _ in
            dlog("🧳 travelerSessionCreated — guest session activa")
            self?.travelerStatus = "guest"
            // Request push now — guest has done their first meaningful action
            // (requested help), so they need to receive buddy-accepted notifications.
            NotificationCenter.default.post(name: .requestPushPermission, object: nil)
        }
    }

    @MainActor
    func validate() async {
        guard AuthService.shared.isLoggedIn else {
            isLoggedIn = false
            return
        }
        isValidating = true
        let valid = await AuthService.shared.validateSession()
        isLoggedIn   = valid

        // If session is valid but TravelerService was never hydrated (first cold
        // launch after installing this version), force one refresh so the backend
        // returns traveler_id + traveler_token and we can hydrate TravelerService.
        // After this single call, travelerId is persisted and this branch is skipped.
        if valid && TravelerService.shared.travelerId == nil {
            dlog("⚠️ [AuthState] session valid but Traveler not hydrated — forcing refresh")
            _ = await AuthService.shared.tryRefresh()
        }

        isValidating = false
    }

    @MainActor
    func didAuthenticate() {
        isLoggedIn = true
        travelerStatus = "verified"
        TravelerService.shared.markVerified(fullName: nil, phone: nil)
    }

    /// Called when a Guest Traveler session is created (first meaningful action).
    @MainActor
    func didCreateGuestSession() {
        travelerStatus = "guest"
    }
}
