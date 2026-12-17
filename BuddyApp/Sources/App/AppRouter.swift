import SwiftUI

// MARK: – AppRouter
// Single source of truth for cross-tab navigation.
// Used as @EnvironmentObject in SwiftUI views, and via .shared from
// non-SwiftUI callers (NotificationRouter, AppDelegate).

final class AppRouter: ObservableObject {
    static let shared = AppRouter()

    @Published var selectedTab: AppTab = .inicio
    /// Pantallas abiertas encima de cada pestaña. Con una abierta no se desliza entre
    /// pestañas: el gesto es para volver atrás o para el mapa (Keyla, 29 Nov 2026).
    @Published var tabDepth: [AppTab: Int] = [:] {
        didSet {
            // De vuelta en la pantalla principal: la barra vuelve al empezar el regreso,
            // no cuando termina de irse el detalle (se sentía lenta, Keyla 2 Dic 2026).
            for (t, d) in tabDepth where d == 0 && (oldValue[t] ?? 0) > 0 && (hideTabBar[t] ?? 0) > 0 {
                hideTabBar[t] = 0
                hideGeneration[t, default: 0] += 1
            }
        }
    }
    /// Sube cada vez que la cuenta se pone en 0 al volver: el detalle que se va tarde
    /// no descuenta la parte de un detalle nuevo abierto enseguida.
    var hideGeneration: [AppTab: Int] = [:]
    /// Pantallas que esconden la barra de pestañas, contadas por pestaña: una página
    /// abierta en Inicio ya no esconde la barra en «Tu negocio» (Keyla, 2 Dic 2026).
    @Published var hideTabBar: [AppTab: Int] = [:]
    var tabBarHidden: Bool { (hideTabBar[selectedTab] ?? 0) > 0 }

    /// "Mis trips" vive en Yo (19 Nov 2026): abre Yo y empuja Mis trips.
    @Published var pendingMyTrips = false
    func openMyTrips() {
        pendingMyTrips = true
        switchTo(.yo)
    }

    /// Conversación con un negocio abierta desde una notificación.
    @Published var pendingBizChat: BusinessChatTarget? = nil

    /// Abre la conversación de la notificación. Si es una pregunta a uno de mis
    /// negocios, activa ese negocio primero para responder como él.
    func openBusinessChat(conversationId: String, farmId: String?) {
        Task { @MainActor in
            if let farmId, AccountStore.shared.businesses.contains(where: { $0.id == farmId }) {
                AccountStore.shared.activeBusinessId = farmId
            }
            switchTo(.conexiones)
            let biz = farmId == nil ? nil : AccountStore.shared.active
            let list = (try? await APIClient.shared.businessConversations(farmId: biz?.id)) ?? []
            let c = list.first { $0.id == conversationId }
            let title = (biz == nil ? c?.businessName : c?.travelerName) ?? (biz == nil ? "Negocio" : "Visitante")
            pendingBizChat = BusinessChatTarget(conversationId: conversationId, title: title, asBusiness: biz != nil)
        }
    }

    /// Perfil de otra persona abierto desde una notificación («empezó a seguirte»).
    @Published var pendingTravelerProfile: String? = nil
    func openTravelerProfile(id: String) {
        pendingTravelerProfile = id
        switchTo(.trips)
    }

    /// Inicio desplazado a la sección Negocios (desde el aviso de Conexiones, Keyla 3 Dic 2026).
    @Published var pendingInicioNegocios = false
    func openInicioNegocios() {
        pendingInicioNegocios = true
        switchTo(.inicio)
    }

    func switchTo(_ tab: AppTab) {
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.72)) {
                self.selectedTab = tab
            }
        }
    }

    func openPlace(lat: Double, lng: Double, name: String) {
        PlaceDeepLink.shared.pending = .init(lat: lat, lng: lng, name: name)
        switchTo(.inicio)
    }

    func openBuddyProfile() {
        switchTo(.yo)
    }
}

// MARK: – Esconder la barra de pestañas
// Una sola forma de esconder la barra flotante en pantallas de detalle (antes cada
// pantalla repetía su par onAppear/onDisappear). Cuenta una sola vez por pantalla,
// aunque onAppear llegue dos veces, y devuelve su parte al irse.
private struct HidesBuddyTabBar: ViewModifier {
    @Environment(\.buddyTab) private var tab
    /// La pestaña en la que se contó (para devolver la parte a la misma).
    @State private var countedTab: AppTab?
    @State private var countedGeneration = 0
    func body(content: Content) -> some View {
        content
            .onAppear {
                guard countedTab == nil else { return }
                let t = tab ?? AppRouter.shared.selectedTab
                countedTab = t
                countedGeneration = AppRouter.shared.hideGeneration[t] ?? 0
                AppRouter.shared.hideTabBar[t, default: 0] += 1
            }
            .onDisappear {
                guard let t = countedTab else { return }
                countedTab = nil
                // Ya se devolvió al volver a la pantalla principal.
                guard countedGeneration == (AppRouter.shared.hideGeneration[t] ?? 0) else { return }
                AppRouter.shared.hideTabBar[t] = max(0, (AppRouter.shared.hideTabBar[t] ?? 0) - 1)
            }
    }
}

private struct BuddyTabKey: EnvironmentKey { static let defaultValue: AppTab? = nil }
extension EnvironmentValues {
    /// La pestaña a la que pertenece esta pantalla.
    var buddyTab: AppTab? {
        get { self[BuddyTabKey.self] }
        set { self[BuddyTabKey.self] = newValue }
    }
}

extension View {
    /// Esconde la barra de pestañas mientras esta pantalla está abierta.
    func hidesBuddyTabBar() -> some View { modifier(HidesBuddyTabBar()) }
}

// MARK: – «Listo» sobre el teclado
// El teclado numérico (precio, tamaño, stock) no trae tecla para cerrarse.
extension View {
    /// Pone «Listo» encima del teclado para cerrarlo.
    func keyboardDoneBar() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Listo") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
                .fontWeight(.semibold)
            }
        }
    }
}


// MARK: – Volver deslizando desde el borde
// Respaldo del gesto del sistema: en pantallas con una galería de fotos de borde a
// borde (lugar turístico, negocio, producto) el gesto de iOS a veces no llegaba y
// deslizar desde la izquierda no volvía (Keyla, 2 Dic 2026). Una franja invisible
// de 20 pt en el borde izquierdo: deslizar a la derecha más de 70 pt vuelve atrás.
private struct EdgeSwipeBack: ViewModifier {
    let action: () -> Void
    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            Color.clear
                .frame(width: 20)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 10)
                        .onEnded { v in
                            if v.translation.width > 70 && abs(v.translation.height) < 80 { action() }
                        }
                )
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// Deslizar a la derecha desde el borde izquierdo ejecuta `action` (normalmente `dismiss()`).
    func edgeSwipeBack(_ action: @escaping () -> Void) -> some View { modifier(EdgeSwipeBack(action: action)) }
}


// MARK: – Pantalla completa que entra y sale como una ventana (derecha ↔ izquierda)
// El buscador se abría desde abajo; Keyla (5 Dic 2026) lo quiere como una pantalla
// más: entra desde la derecha, «atrás» la cierra hacia la derecha y deslizar a la
// derecha desde el borde la arrastra con el dedo.

private struct SlideDismissKey: EnvironmentKey { static let defaultValue: (() -> Void)? = nil }
extension EnvironmentValues {
    /// Cierra la pantalla con la animación hacia la derecha (si se abrió con `slideCover`).
    var slideDismiss: (() -> Void)? {
        get { self[SlideDismissKey.self] }
        set { self[SlideDismissKey.self] = newValue }
    }
}

private struct SlideScreen<Content: View>: View {
    @Binding var isPresented: Bool
    let content: Content
    @State private var offset: CGFloat = UIScreen.main.bounds.width

    var body: some View {
        content
            .environment(\.slideDismiss, close)
            .offset(x: offset)
            // Deslizar desde el borde izquierdo (gesto de borde del sistema): la pantalla sigue al dedo.
            .background(EdgePan(
                changed: { dx in offset = max(0, dx) },
                ended: { dx, vx in
                    if dx > 100 || vx > 600 { close() }
                    else { withAnimation(.spring(duration: 0.3)) { offset = 0 } }
                }))
            .background(ClearCoverBackground())
            .onAppear { withAnimation(.easeOut(duration: 0.2)) { offset = 0 } }  // más rápida (Keyla, 13 Dic 2026)
    }

    private func close() {
        withAnimation(.easeIn(duration: 0.18)) { offset = UIScreen.main.bounds.width }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            // Sin la animación de modal (bajar): la pantalla ya salió por la derecha.
            UIView.setAnimationsEnabled(false)
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { isPresented = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { UIView.setAnimationsEnabled(true) }
        }
    }
}

/// UIScreenEdgePanGestureRecognizer en la vista que aloja la pantalla completa.
private struct EdgePan: UIViewRepresentable {
    let changed: (CGFloat) -> Void
    let ended: (CGFloat, CGFloat) -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIView {
        let v = Host(); v.coordinator = context.coordinator
        v.isUserInteractionEnabled = false
        return v
    }
    /// Pone el gesto de borde en la ventana mientras la pantalla está abierta y lo quita al cerrarse.
    final class Host: UIView {
        weak var coordinator: Coordinator?
        private var gesture: UIScreenEdgePanGestureRecognizer?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let g = gesture { g.view?.removeGestureRecognizer(g); gesture = nil }
            guard let window, let coordinator else { return }
            let g = UIScreenEdgePanGestureRecognizer(target: coordinator, action: #selector(Coordinator.pan(_:)))
            g.edges = .left
            window.addGestureRecognizer(g)
            gesture = g
        }
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.changed = changed; context.coordinator.ended = ended
    }
    final class Coordinator: NSObject {
        var changed: (CGFloat) -> Void = { _ in }
        var ended: (CGFloat, CGFloat) -> Void = { _, _ in }
        @objc func pan(_ g: UIScreenEdgePanGestureRecognizer) {
            let dx = g.translation(in: g.view).x
            switch g.state {
            case .changed: changed(dx)
            case .ended, .cancelled: ended(dx, g.velocity(in: g.view).x)
            default: break
            }
        }
    }
}

/// Fondo transparente para la pantalla completa: se ve Inicio detrás mientras se desliza.
private struct ClearCoverBackground: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        DispatchQueue.main.async { v.superview?.superview?.backgroundColor = .clear }
        return v
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// Abre una `slideCover` sin la animación de abajo hacia arriba del sistema.
func presentSlide(_ set: () -> Void) {
    // Sin la animación de modal (subir): la pantalla entra desde la derecha.
    UIView.setAnimationsEnabled(false)
    var t = Transaction(); t.disablesAnimations = true
    withTransaction(t, set)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { UIView.setAnimationsEnabled(true) }
}

extension View {
    /// `slideCover` con un elemento (como `fullScreenCover(item:)`).
    func slideCover<Item: Identifiable, C: View>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> C) -> some View {
        slideCover(isPresented: Binding(get: { item.wrappedValue != nil },
                                        set: { if !$0 { item.wrappedValue = nil } })) {
            if let it = item.wrappedValue { content(it) }
        }
    }

    /// Como `fullScreenCover`, pero entra desde la derecha y se cierra hacia la derecha.
    func slideCover<C: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> C) -> some View {
        fullScreenCover(isPresented: Binding(
            get: { isPresented.wrappedValue },
            set: { isPresented.wrappedValue = $0 })) {
            SlideScreen(isPresented: isPresented, content: content())
                // Fondo transparente desde el primer cuadro: antes se veía un destello blanco (13 Dic 2026).
                .presentationBackground(.clear)
        }
    }
}

// MARK: – Ajuste guardado que solo avisa de su propio cambio (17 Dic 2026)
/// Se usa como @AppStorage, pero para una sola pantalla. Con un punto en la clave, @AppStorage
/// redibuja por CUALQUIER ajuste que se guarde, y el mapa de Google guarda uno cada vez que se
/// acomoda: con una ficha abierta desde Buscar, Inicio y el mapa se redibujaban sin parar (80 % del procesador).
@propertyWrapper struct SavedSetting<Value>: DynamicProperty {
    private let key: String
    @State private var value: Value
    init(wrappedValue: Value, _ key: String) {
        self.key = key
        _value = State(initialValue: UserDefaults.standard.object(forKey: key) as? Value ?? wrappedValue)
    }
    var wrappedValue: Value {
        get { value }
        nonmutating set { value = newValue; UserDefaults.standard.set(newValue, forKey: key) }
    }
}
