import SwiftUI
import Combine
import CoreLocation

// MARK: – APP TAB

enum AppTab: Int, CaseIterable {
    case inicio, trips, conexiones, yo

    // Iconos de la barra (19 Nov 2026): una sola familia SF Symbols que dice
    // la función de cada tab — descubrir, viajes, conversaciones, perfil.
    var icon: String {
        switch self {
        case .inicio:     return "safari"
        case .trips:      return "globe.americas"
        case .conexiones: return "bubble.left.and.bubble.right"
        case .yo:         return "person"
        }
    }
    var activeIcon: String {
        switch self {
        case .inicio:     return "safari.fill"
        case .trips:      return "globe.americas.fill"
        case .conexiones: return "bubble.left.and.bubble.right.fill"
        case .yo:         return "person.fill"
        }
    }
    var label: String {
        switch self {
        case .inicio:     return "Inicio"
        case .trips:      return "Comunidad"
        case .conexiones: return "Conexiones"
        case .yo:         return "Yo"
        }
    }
}

// MARK: – ROOT VIEW

struct RootView: View {
    /// Tiempo por pestaña: la de Yo es «Mi negocio» cuando hay un negocio activo.
    private func trackTab() {
        let tab = router.selectedTab
        let screen: TelemetryEvent.Screen = switch tab {
        case .inicio: .inicio
        case .trips: .community
        case .conexiones: .conexiones
        case .yo: accounts.active != nil ? .businessHome : .yo
        }
        ScreenTime.shared.select(tab: tab.rawValue, screen: screen)
    }
    /// Teclado abierto: la barra de pestañas se esconde (Keyla, 24 Nov 2026).
    @State private var keyboardVisible = false
    @EnvironmentObject var locationService: LocationService
    @EnvironmentObject var routeStore: RouteStore
    @EnvironmentObject var authState: AuthState
    @EnvironmentObject var router: AppRouter
    @StateObject private var chatStore = ChatStore.shared
    @ObservedObject private var bizPending = BizPending.shared
    @ObservedObject private var accounts = AccountStore.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // Barra FLOTANTE propia (aprobada por Keyla, 19 Nov 2026): cápsula
        // sobre el contenido. El TabView no pasa un safeAreaInset a sus
        // páginas, así que cada tab reserva el alto de la barra con
        // safeAreaPadding y el último elemento nunca queda tapado.
        // Pestañas en fila, como Facebook (Keyla, 29 Nov 2026): tocar una pestaña desliza
        // toda la pantalla hacia ella y se puede pasar a la vecina deslizando el dedo.
        TabPager(selection: $router.selectedTab,
                 // También con una pantalla abierta por navigationDestination(item:), que no
                 // cuenta en tabDepth (una publicación de Comunidad): se reconoce porque
                 // esconde la barra. Sin esto, deslizar en la publicación cambiaba a Inicio
                 // y la dejaba abierta (Keyla, 3 Dic 2026).
                 locked: (router.tabDepth[router.selectedTab] ?? 0) > 0 || router.tabBarHidden) { tab in
            switch tab {
            case .inicio: InicioView().floatingTabBarSpace().perfTabAppear("inicio").environment(\.buddyTab, .inicio)
            case .trips: CommunityView().floatingTabBarSpace().perfTabAppear("comunidad").environment(\.buddyTab, .trips)
            case .conexiones: ConexionesView().environmentObject(chatStore).floatingTabBarSpace().perfTabAppear("conexiones").environment(\.buddyTab, .conexiones)
            case .yo: YoView().environmentObject(authState).environmentObject(routeStore).floatingTabBarSpace().perfTabAppear("yo").environment(\.buddyTab, .yo)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Aviso de subida de fotos sobre todas las pestañas (Keyla, 25 Nov 2026).
        .overlay(alignment: .top) { UploadStatusBanner().padding(.top, 4) }
        .overlay(alignment: .bottom) {
            GlassTabBar(selection: $router.selectedTab, unreadChats: chatStore.totalUnread + bizPending.count)
                .padding(.horizontal, Spacing.edge)
                // Un poco más abajo, dentro de la zona del indicador de inicio
                // (Keyla, 19 Nov 2026); el indicador sigue visible debajo.
                .offset(y: 16)
                // Con el teclado abierto la barra se esconde: subía con el teclado
                // y quedaba cortada encima (Keyla, 24 Nov 2026).
                .opacity(keyboardVisible || router.tabBarHidden ? 0 : 1)
                .allowsHitTesting(!keyboardVisible && !router.tabBarHidden)
                .animation(.easeOut(duration: 0.15), value: keyboardVisible)
                .animation(.easeOut(duration: 0.15), value: router.tabBarHidden)
        }
        // Llega una pregunta o respuesta con la app abierta: actualizar el círculo rojo.
        .onReceive(NotificationCenter.default.publisher(for: .pushReceivedForeground)) { _ in
            Task { await BizPending.shared.refresh(); await OtherAccountsUnread.shared.refresh() }
        }
        .onReceive(AccountStore.shared.$activeBusinessId.removeDuplicates().dropFirst()) { _ in
            Task { await BizPending.shared.refresh(); await OtherAccountsUnread.shared.refresh() }
        }
        .task { await OtherAccountsUnread.shared.refresh() }
        .onAppear { trackTab() }
        .onChange(of: router.selectedTab) { _, _ in trackTab() }
        .onChange(of: accounts.active != nil) { _, _ in trackTab() }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardVisible = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
        // Notificación de un negocio: su conversación se abre directo.
        .fullScreenCover(item: $router.pendingBizChat, onDismiss: { Task { await BizPending.shared.refresh() } }) { t in
            BusinessChatView(target: t)
        }
        // Sesión de cuenta verificada expirada (p. ej. tras reinstalar): pedir
        // login con la misma cuenta en vez de seguir como guest nuevo.
        .sheet(isPresented: $authState.sessionNeedsReauth) {
            IdentitySheet(purpose: .reauth) {
                authState.sessionNeedsReauth = false
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                // Solo carga y stream si hay sesión activa
                if authState.isLoggedIn {
                    Task { await chatStore.load() }
                    Task { await BizPending.shared.refresh() }
                    chatStore.startEventStream()
                }
                // Volver al frente: reanudar el GPS si hay permiso.
                if locationService.authorizationStatus == .authorizedWhenInUse
                    || locationService.authorizationStatus == .authorizedAlways {
                    locationService.startTracking()
                }
            } else if phase == .background {
                chatStore.stopEventStream()
                // En background nadie mira el Home: sin esto el GPS seguía
                // encendido con la app minimizada.
                locationService.stopTracking()
            }
        }
        // Cuando el usuario se autentica: arrancar SSE + pedir push
        .onChange(of: authState.isLoggedIn) { _, loggedIn in
            if loggedIn {
                Task { await chatStore.load() }
                chatStore.startEventStream()
                // Pedir permiso de push la primera vez que el usuario se autentica
                UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .first?.windows.first.map { _ in }
                // Delegamos a appDelegate a través de BuddyAppApp — evita referencia circular
                NotificationCenter.default.post(name: .requestPushPermission, object: nil)
            } else {
                // Logout: limpiar estado de chat
                chatStore.stopEventStream()
                Task { await chatStore.clearAfterLogout() }
            }
        }
        .modifier(RootViewEvents(
            chatStore: chatStore,
            locationService: locationService,
            routeStore: routeStore,
            authState: authState,
            router: router
        ))
    }
}

// Extraído para aliviar el type-checker de SwiftUI con la cadena de modificadores.
private struct RootViewEvents: ViewModifier {
    let chatStore: ChatStore
    let locationService: LocationService
    let routeStore: RouteStore
    let authState: AuthState
    let router: AppRouter

    func body(content: Content) -> some View {
        content
            .onChange(of: router.selectedTab) { _, tab in
                // La hora en blanco es solo de la portada de Inicio (13 Dic 2026).
                InicioStatusBar.apply(tab == .inicio && InicioStatusBar.wantsLight)
                if tab == .conexiones, authState.isLoggedIn {
                    Task { await chatStore.load() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .helpOfferReceived)) { _ in
                if authState.isLoggedIn { Task { await chatStore.load() } }
            }
            .onAppear {
                if authState.isLoggedIn { chatStore.startEventStream() }
                locationService.requestPermission()
                locationService.onRegionEnter = { id in
                    guard let uuid = UUID(uuidString: id) else { return }
                    DispatchQueue.main.async {
                        routeStore.collect(placeId: uuid)
                        Haptic.success()
                    }
                }
            }
            .onChange(of: locationService.userLocation) { _, loc in
                guard let coord = loc.map({ $0.coordinate }) else { return }
                routeStore.buildRouteIfNeeded(near: coord)
                locationService.startMonitoring(places: routeStore.route.places)
            }
            .onChange(of: locationService.authorizationStatus) { _, status in
                if status == CLAuthorizationStatus.authorizedWhenInUse
                    || status == CLAuthorizationStatus.authorizedAlways {
                    locationService.startTracking()
                }
            }
            .overlay {
                if let place = routeStore.unlockedPlace {
                    StickerUnlockSheet(place: place) { routeStore.dismissUnlock() }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .animation(.spring(response: 0.45, dampingFraction: 0.8),
                                   value: routeStore.unlockedPlace?.id)
                        .zIndex(999)
                        .ignoresSafeArea()
                }
            }
            .sheet(item: Binding(
                get: { chatStore.pendingFeedbackMatch },
                set: { chatStore.pendingFeedbackMatch = $0 }
            )) { m in
                let name = m.buddy?.fullName?.components(separatedBy: " ").first?.lowercased() ?? "tu buddy"
                CloseFeedbackSheet(buddyName: name, buddyAvatarUrl: m.buddy?.avatarUrl, isMandatory: true) { feeling, pressure in
                    Task {
                        try? await APIClient.shared.submitFeedback(matchId: m.id, feeling: feeling, commercialPressure: pressure)
                        FeedbackTracker.markSubmitted(m.id)
                        await MainActor.run { chatStore.pendingFeedbackMatch = nil }
                    }
                } onDismiss: { }
            }
    }
}



// MARK: – GLASS TAB BAR
// Floating capsule (Villa Rica, approved by Keyla 19 Nov 2026). Every tab
// shows icon + label. The active tab sits on a soft forest pill.
// Liquid Glass on iOS 26+, regular material before.

struct GlassTabBar: View {
    @Binding var selection: AppTab
    var unreadChats: Int = 0
    /// Modo negocio (prototipo): el 4.º tab muestra el negocio activo.
    @ObservedObject private var accounts = AccountStore.shared
    /// Un solo fondo que se desliza entre pestañas (Keyla, 29 Nov 2026), no cuatro que aparecen.
    @ObservedObject private var pager = TabPagerProgress.shared
    @ObservedObject private var otherUnread = OtherAccountsUnread.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func label(_ tab: AppTab) -> String {
        tab == .yo ? (accounts.active != nil ? "Negocio" : tab.label) : tab.label
    }
    /// Íconos de la barra (Iconografía v2, Keyla 1 Dic 2026): contorno si está
    /// inactiva, relleno si está activa; la brújula-hoja de Explorar lleva la semilla.
    /// El negocio sigue con su tienda (SF Symbol) hasta que tenga dibujo propio.
    @ViewBuilder private func tabIcon(_ tab: AppTab, _ active: Bool) -> some View {
        let color = active ? Color.tituloVerde : Color.tabBarInactive
        switch tab {
        case .yo where accounts.active != nil:
            Image(systemName: icon(tab, active)).font(.system(size: 19, weight: active ? .semibold : .regular))
        case .inicio:     BuddyIcon(name: active ? .explorarActivo : .explorar, size: 24, color: color)
        case .trips:      BuddyIcon(name: active ? .comunidadActivo : .comunidad, size: 24, color: color)
        case .conexiones: BuddyIcon(name: active ? .conexionesActivo : .conexiones, size: 24, color: color)
        case .yo:         BuddyIcon(name: active ? .yoActivo : .yo, size: 24, color: color)
        }
    }

    private func icon(_ tab: AppTab, _ active: Bool) -> String {
        if tab == .yo, accounts.active != nil { return active ? "storefront.fill" : "storefront" }
        return active ? tab.activeIcon : tab.icon
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(AppTab.allCases, id: \.rawValue) { tab in
                let active = Int(pager.progress.rounded()) == tab.rawValue
                let badge  = tab == .conexiones ? unreadChats : (tab == .yo ? otherUnread.count : 0)

                Button {
                    if Int(pager.progress.rounded()) == tab.rawValue { // la página visible, no `selection` (se actualiza al terminar)
                        // Re-tap del tab activo → recargar / volver arriba
                        Haptic.light()
                        NotificationCenter.default.post(name: .tabReselected, object: tab.rawValue)
                        return
                    }
                    Haptic.select()
                    // Velocidad (Keyla, 20 Nov 2026): la pantalla cambia al
                    // instante, como las pestañas nativas. Antes el cambio iba
                    // dentro de un resorte y TODA la pantalla nueva se animaba
                    // (~1 s hasta quedar quieta). La animación queda solo en la
                    // barra (ver .animation abajo).
                    PerfLog.tabTapAt = Date()
                    // La página se mueve primero; `selection` cambia al terminar (TabPager),
                    // así el trabajo de las pestañas no frena el primer cuadro.
                    TabJump.shared.target.send(tab)
                } label: {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            tabIcon(tab, active)
                                .frame(height: 22)
                                .padding(.trailing, badge > 0 ? 10 : 0)

                            if badge > 0 {
                                UnreadBadge(count: badge).offset(x: 8, y: -5)
                            }
                        }
                        Text(label(tab))
                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(active ? Color.tituloVerde : Color.tabBarInactive)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label(tab))
                .accessibilityValue(badge > 0 ? "\(badge) sin leer" : "")
                .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
            }
        }
        // Un solo fondo verde que sigue a la página en cada cuadro (Keyla, 29 Nov 2026):
        // al deslizar con el dedo o al tocar, barra y pantalla se mueven juntas.
        .background {
            GeometryReader { g in
                let slot = (g.size.width - 3 * 4) / 4
                Capsule().fill(Color.sageTint)
                    .frame(width: slot, height: g.size.height)
                    .offset(x: pager.progress * (slot + 4))
            }
        }
        .padding(6)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: Int(pager.progress.rounded()))
        .floatingTabBarSurface()
    }
}

private struct FloatingTabBarSurface: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.border, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.10), radius: 14, y: 6)
        }
    }
}

private extension View {
    func floatingTabBarSurface() -> some View { modifier(FloatingTabBarSurface()) }
}

// Sin animación propia al cambiar de pestaña (Keyla, 29 Nov 2026): el TabView de iOS ya
// hace un fundido corto. Con un fundido extra encima se veía doble y el título saltaba
// (validado cuadro por cuadro en el simulador).
/// Posición de la página (0 = Inicio … 3 = Yo, con decimales mientras se mueve).
/// Objeto aparte: solo la barra lo observa, así las pestañas no se redibujan en cada cuadro.
final class TabPagerProgress: ObservableObject {
    static let shared = TabPagerProgress()
    @Published var progress: CGFloat = 0
}

/// Toque en la barra: va directo al paginador sin pasar por `selection` (que redibuja todo).
final class TabJump {
    static let shared = TabJump()
    let target = PassthroughSubject<AppTab, Never>()
}

private extension View {
    /// iOS 18+: la posición del scroll en cada cuadro (la barra sigue al dedo).
    /// iOS 17: la barra salta al tab elegido con una animación corta.
    @ViewBuilder func reportsPagerProgress(selection: AppTab) -> some View {
        if #available(iOS 18, *) {
            onScrollGeometryChange(for: CGFloat.self) { g in
                g.contentOffset.x / max(g.containerSize.width, 1)
            } action: { _, v in
                let p = min(max(v, 0), CGFloat(AppTab.allCases.count - 1))
                if abs(TabPagerProgress.shared.progress - p) > 0.001 { TabPagerProgress.shared.progress = p }
            }
        } else {
            onChange(of: selection, initial: true) { _, t in
                withAnimation(.easeOut(duration: 0.25)) { TabPagerProgress.shared.progress = CGFloat(t.rawValue) }
            }
        }
    }
}

/// Las cuatro pestañas una al lado de la otra en un ScrollView horizontal con paginado
/// nativo (UIKit decide entre el deslizamiento de la página y los carruseles de adentro:
/// un carrusel se mueve solo él y nunca cambia de pestaña). Cada pestaña se arma la
/// primera vez que se ve o queda al lado de la visible, y después sigue viva (scroll,
/// datos y búsquedas se conservan). `selection` es la única fuente: la barra y el dedo
/// la cambian; la posición del scroll solo la refleja.
private struct TabPager<Page: View>: View {
    @Binding var selection: AppTab
    /// Hay una pantalla abierta encima: no se desliza entre pestañas.
    let locked: Bool
    @ViewBuilder let page: (AppTab) -> Page
    @State private var position: AppTab?
    @State private var built: Set<AppTab> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    Group {
                        if built.contains(tab) { page(tab) } else { Color.canvas }
                    }
                    .containerRelativeFrame(.horizontal)
                    // Dentro del pager iOS no sube nada por el teclado: cada pestaña lo
                    // hace aquí, una sola vez para todas sus pantallas (Keyla, 4 Dic 2026).
                    .avoidsKeyboardInPager()
                    // Para las pruebas de pantalla: saber qué página se ve (3 Dic 2026).
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("tabPage-\(tab.rawValue)")
                    .id(tab)
                }
            }
            .scrollTargetLayout()
        }
        .reportsPagerProgress(selection: selection)
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $position)
        .scrollDisabled(locked)
        .background(Color.canvas)
        .onAppear {
            position = selection
            build(around: selection)
        }
        // Las demás pestañas se arman un poco después de abrir la app: al saltar de
        // Comunidad a Yo la página ya tiene contenido y no pasa una página vacía.
        .task {
            try? await Task.sleep(for: .seconds(1.5))
            built.formUnion(AppTab.allCases)
        }
        .onChange(of: selection) { _, new in move(to: new) }
        .onReceive(TabJump.shared.target) { move(to: $0) }
        .onChange(of: position) { _, p in
            // `selection` se actualiza cuando la página ya se detuvo: cambiarla redibuja
            // las pestañas y, hecho a mitad del movimiento, se notaba un tirón.
            guard let p, p != selection else { return }
            commit?.cancel()
            commit = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(260))
                guard !Task.isCancelled, position == p else { return }
                selection = p
            }
        }
    }

    @State private var commit: Task<Void, Never>?

    private func move(to tab: AppTab) {
        let wasBuilt = built.contains(tab)
        build(around: tab)
        // `position` puede quedar en la pestaña pedida aunque el paginado no llegó
        // a moverse (salto animado cortado al volver de un detalle): la barra ya no
        // respondía a esa pestaña (3 Dic 2026). Se compara con la página que se ve.
        if position == tab && visiblePage != tab {
            position = nil
            DispatchQueue.main.async { scroll(to: tab) }
            return
        }
        guard position != tab else { return }
        // Si la página recién se arma, mover en la misma pasada se perdía: el
        // salto a Yo desde Inicio o Comunidad no hacía nada (2 Dic 2026).
        // Se mueve en la siguiente vuelta, ya con la página en el árbol.
        if !wasBuilt {
            DispatchQueue.main.async { scroll(to: tab) }
        } else {
            scroll(to: tab)
        }
    }

    /// La página que de verdad está en pantalla (iOS 18+: medida del scroll).
    private var visiblePage: AppTab? {
        if #available(iOS 18, *) {
            return AppTab(rawValue: Int(TabPagerProgress.shared.progress.rounded()))
        }
        return position
    }

    private func scroll(to tab: AppTab) {
        guard position != tab else { return }
        // Más de una página: sin animación. El paginado cancelaba el salto
        // animado de Inicio o Comunidad a Yo y la pestaña no cambiaba
        // (2 Dic 2026). Al instante, como las pestañas nativas.
        let far = abs((visiblePage ?? selection).rawValue - tab.rawValue) > 1
        if reduceMotion || far { position = tab }
        // Sin rebote y sin arranque brusco: con la curva anterior el primer cuadro ya iba al 60 %.
        // Más rápido (Keyla, 13 Dic 2026: 0.34 s → 0.22 s).
        else { withAnimation(.spring(duration: 0.22, bounce: 0)) { position = tab } }
    }

    /// La pestaña visible y sus vecinas, para que al deslizar no aparezca una página vacía.
    private func build(around tab: AppTab) {
        let i = tab.rawValue
        for t in AppTab.allCases where abs(t.rawValue - i) <= 1 { built.insert(t) }
    }
}

extension View {
    /// Alto que ocupa la barra flotante (cápsula 62 + margen 4 + aire 10).
    func floatingTabBarSpace() -> some View { safeAreaPadding(.bottom, 76) }
    /// Tiempo real desde el toque en la barra hasta que la pestaña se dibuja.
    func perfTabAppear(_ name: String) -> some View {
        onAppear {
            guard let t = PerfLog.tabTapAt else { return }
            DispatchQueue.main.async { PerfLog.ms("pestaña-\(name)", since: t); PerfLog.tabTapAt = nil }
        }
    }
}

/// Círculo rojo con el número de pendientes. Uno solo para la pestaña
/// Conexiones y las filas de conversaciones (Keyla, 25 Nov 2026).
struct UnreadBadge: View {
    let count: Int
    var body: some View {
        Text("\(min(count, 99))")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, count > 9 ? 4 : 0)
            .frame(minWidth: 17, minHeight: 17)
            .background(Color.errorRed)
            .clipShape(Capsule())
            .accessibilityLabel(count == 1 ? "1 sin responder" : "\(count) sin responder")
    }
}

// MARK: - Subida de fotos

/// Estado de la subida de fotos al publicar (Keyla, 25 Nov 2026): en Villa Rica
/// el 3G/4G es lento y la persona tiene que saber que su foto se está subiendo,
/// que terminó, o que falló y puede reintentar (sin volver a agregarla).
@MainActor
final class UploadStatus: ObservableObject {
    static let shared = UploadStatus()

    enum Phase: Equatable {
        case hidden
        case uploading(current: Int, total: Int)
        case done
        case failed
    }

    @Published private(set) var phase: Phase = .hidden
    private var retry: (() async -> Void)?
    private var total = 0
    private var hideTask: Task<Void, Never>?

    func start(total: Int) {
        hideTask?.cancel()
        self.total = total
        phase = .uploading(current: 1, total: total)
    }

    func progress(current: Int) {
        phase = .uploading(current: current, total: max(total, current))
    }

    /// Solo avisa "listo" si se estaba mostrando la subida.
    func finished() {
        guard case .uploading = phase else { return }
        phase = .done
        NotificationCenter.default.post(name: .uploadsFinished, object: nil)
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.phase = .hidden
        }
    }

    func failed(retry: @escaping () async -> Void) {
        hideTask?.cancel()
        self.retry = retry
        phase = .failed
    }

    func tapRetry() {
        guard let retry else { return }
        self.retry = nil
        phase = .uploading(current: 1, total: max(total, 1))
        Task { await retry() }
    }

    func dismiss() { hideTask?.cancel(); retry = nil; phase = .hidden }
}

struct UploadStatusBanner: View {
    @ObservedObject var status = UploadStatus.shared

    var body: some View {
        Group {
            switch status.phase {
            case .hidden:
                EmptyView()
            case .uploading(let current, let total):
                row {
                    ProgressView().tint(Color.brand)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(total > 1 ? "Subiendo foto \(current) de \(total)…" : "Subiendo tu foto…")
                            .font(BT.headline).foregroundStyle(Color.ink)
                        Text("Con señal lenta puede tardar un poco. Puedes seguir usando la app.")
                            .font(BT.footnote).foregroundStyle(Color.inkMuted)
                    }
                }
            case .done:
                row {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.brand)
                    Text("Listo, tu publicación ya está arriba")
                        .font(BT.headline).foregroundStyle(Color.ink)
                }
            case .failed:
                row {
                    Image(systemName: "wifi.exclamationmark").foregroundStyle(Color.errorRed)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No se pudo subir la foto")
                            .font(BT.headline).foregroundStyle(Color.ink)
                        Text("Revisa tu señal. Tus fotos siguen guardadas, no las agregues otra vez.")
                            .font(BT.footnote).foregroundStyle(Color.inkMuted)
                    }
                    Spacer(minLength: 4)
                    Button("Reintentar") { status.tapRetry() }
                        .font(BT.headline).foregroundStyle(Color.brand)
                }
                .onTapGesture(count: 2) { status.dismiss() }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: status.phase)
    }

    private func row<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 12) { content() }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
            .padding(.horizontal, Spacing.edge)
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .combine)
    }
}


// MARK: – Teclado dentro del pager (Keyla, 4 Dic 2026)
// El ScrollView horizontal de las pestañas no pasa el teclado a sus páginas: los
// campos quedaban tapados y la página entera podía correrse hacia arriba. Cada
// página escucha un solo aviso del teclado, se acorta lo que el teclado tapa y lo
// hace con la misma curva y duración del teclado. Vale para todas las pantallas
// de la pestaña, también las que se abren encima (navegación).
func keyboardAnimation(_ n: Notification) -> Animation {
    let d = (n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
    return d > 0 ? .timingCurve(0.38, 0.7, 0.125, 1, duration: d) : .linear(duration: 0)
}

private struct PagerKeyboardAvoidance: ViewModifier {
    func body(content: Content) -> some View {
        content
            // iOS ya acorta las pantallas por el teclado; lo que faltaba era llevar
            // a la vista el campo donde se escribe (y volver al cerrar).
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
                let end = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
                if end.minY < UIScreen.main.bounds.height { FocusedFieldReveal.reveal(keyboardTop: end.minY, notification: n) }
                else { FocusedFieldReveal.restore(notification: n) }
            }
    }
}

/// Al abrirse el teclado, el campo donde se escribe se desplaza a la vista en el
/// mismo movimiento del teclado (no después). Un solo cálculo: dónde quedará el
/// borde visible de su lista y cuánto falta para que el campo quede encima.
enum FocusedFieldReveal {
    private static weak var found: UIResponder?

    private static var lastRun = Date.distantPast

    static func reveal(keyboardTop: CGFloat, notification n: Notification) {
        // Cada pestaña escucha el teclado: el mismo aviso se atiende una sola vez.
        guard Date().timeIntervalSince(lastRun) > 0.1 else { return }
        lastRun = Date()
        let d = (n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        let c = (n.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? 7
        scrollToField(keyboardTop: keyboardTop, duration: d, curve: c)
        // La barra Guardar sube con el teclado y cambia el espacio de la lista: se vuelve a medir al terminar.
        DispatchQueue.main.asyncAfter(deadline: .now() + d + 0.05) {
            scrollToField(keyboardTop: keyboardTop, duration: 0.2, curve: c)
        }
    }

    private static func scrollToField(keyboardTop: CGFloat, duration d: Double, curve c: UInt) {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.buddyCaptureFirstResponder), to: nil, from: nil, for: nil)
        guard let field = found as? UIView, let window = field.window else { return }
        var v = field.superview
        var scroll: UIScrollView?
        while let cur = v {
            // La lista vertical que lo contiene (no el pager de pestañas, que es horizontal).
            if let sv = cur as? UIScrollView, sv.contentSize.width <= sv.bounds.width + 1 { scroll = sv; break }
            v = cur.superview
        }
        guard let scroll else { return }
        let fieldRect = field.convert(field.bounds, to: window)
        let scrollRect = scroll.convert(scroll.bounds, to: window)
        // Lo que queda visible: encima del teclado y de la barra fija de abajo (Guardar).
        let barHeight = max(0, scroll.adjustedContentInset.bottom - window.safeAreaInsets.bottom)
        // Borde de arriba de la barra Guardar en pantalla. Si ya subió con el teclado, el espacio
        // de abajo de la lista ya lo cuenta: no hay que sumar el teclado otra vez.
        let barTop = scrollRect.maxY - scroll.adjustedContentInset.bottom
        let lifted = barTop < keyboardTop - 1
        let grow = lifted ? 0 : max(0, scrollRect.maxY - keyboardTop)
        let visibleBottom = (lifted ? barTop : min(scrollRect.maxY, keyboardTop) - barHeight) - 16
        // Campos altos (varias líneas): basta que se vea el comienzo.
        let wanted = min(fieldRect.maxY, fieldRect.minY + 120)
        let delta = wanted - visibleBottom
        guard delta > 0 else { return }
        let maxY = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom + grow - scroll.bounds.height)
        let y = min(scroll.contentOffset.y + delta, maxY)
        if moved !== scroll { moved = scroll; movedFrom = scroll.contentOffset.y }
        UIView.animate(withDuration: d, delay: 0, options: UIView.AnimationOptions(rawValue: c << 16)) {
            scroll.contentOffset.y = y
        }
    }

    /// La lista que se movió por el teclado y dónde estaba antes.
    private static weak var moved: UIScrollView?
    private static var movedFrom: CGFloat = 0

    /// Al cerrarse el teclado, la lista vuelve a donde estaba (sin dejar un hueco
    /// abajo), con el mismo movimiento del teclado.
    static func restore(notification n: Notification) {
        guard let scroll = moved else { return }
        moved = nil
        let maxY = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
        let y = min(movedFrom, maxY)
        let d = (n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        let c = (n.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? 7
        UIView.animate(withDuration: d, delay: 0, options: UIView.AnimationOptions(rawValue: c << 16)) {
            scroll.contentOffset.y = y
        }
    }

    fileprivate static func capture(_ r: UIResponder) { found = r }
}

extension UIResponder {
    @objc func buddyCaptureFirstResponder() { FocusedFieldReveal.capture(self) }
}

extension View {
    func avoidsKeyboardInPager() -> some View { modifier(PagerKeyboardAvoidance()) }
}

/// Sube una barra inferior (botón Guardar) sobre el teclado. Si iOS ya acortó la pantalla, no hace nada.
/// Se pone en el contenido de `.safeAreaInset(edge: .bottom)`: su borde de abajo queda fijo, así que medirlo es seguro.
struct KeyboardLift: ViewModifier {
    @State private var lift: CGFloat = 0
    @State private var bottomY: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .padding(.bottom, lift)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottomY = $0 }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
                guard let end = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                let hiding = end.minY >= UIScreen.main.bounds.height
                withAnimation(keyboardAnimation(n)) { lift = hiding ? 0 : max(0, bottomY - end.minY) }
            }
    }
}
extension View { func liftsAboveKeyboard() -> some View { modifier(KeyboardLift()) } }
