import SwiftUI
import MapKit
import PhotosUI

struct TripDetailView: View {
    let route: Route
    var match: APIMatch? = nil
    var journey: APIJourney? = nil
    var unreadCount: Int = 0
    /// Respaldo para el conteo de buddies cuando no hay un journey propio de
    /// por medio — al browsear un lugar de la comunidad desde el Home, no
    /// existe "tu trip" a este destino, pero igual queremos mostrar quién
    /// puede ayudar ahí.
    var destinationId: String? = nil
    /// Lugar a preseleccionar al entrar — el mismo spot que se tocó en la
    /// tarjeta que abrió este mapa. Sin esto, se entra al mapa completo del
    /// destino sin foco, y hay que buscar el pin entre todos los demás.
    var focusPlaceId: String? = nil
    /// El lugar enfocado armado con lo que ya se sabe (tarjeta, nombre y coords):
    /// si no aparece entre los lugares cargados, se abre igual su ficha (Keyla, 2 Dic 2026).
    var focusFallback: Place? = nil
    /// Abierto desde una categoría de Inicio ("Productos locales"): el mapa y
    /// el carril muestran solo esos lugares. El usuario puede quitar el filtro.
    var categoryFilter: String? = nil
    @State private var filterCleared = false
    private var activeFilter: String? { filterCleared ? nil : categoryFilter }
    @EnvironmentObject var locationService: LocationService
    @EnvironmentObject var routeStore: RouteStore
    @EnvironmentObject var router: AppRouter
    @Environment(\.dismiss) var dismiss

    @State private var camera: MapCameraPosition
    @State private var selectedPlace: Place? = nil
    /// Negocio tocado en el mapa o en la lista: abre su ficha a pantalla completa (Keyla, 2 Dic 2026).
    @State private var businessPage: APIPlaceCard? = nil
    /// El dueño editando su negocio (Mi negocio) sigue con el panel de siempre.
    @Environment(\.businessEdit) private var businessEditCtx
    /// Lugar para el que se muestra el diálogo "Cómo llegar" (Google Maps / Waze / Apple Maps)
    @State private var navigationTarget: Place? = nil
    @State private var showChat = false
    @State private var showContactar = false
    @State private var showQRScanner = false
    @State private var showCancelConfirm = false
    @State private var shareItem: URL? = nil
    @State private var tripStatus: String = "active"
    @State private var buddyCount: Int? = nil
    @State private var resolvedDestinationId: String? = nil
    /// Carga progresiva: mostramos lotes de 10 (rail + mapa). Al deslizar el rail
    /// hasta el final se revelan los siguientes 10 y aparecen como markers.
    @State private var visibleCount = 10
    @State private var orderedIds: [UUID] = []   // orden congelado de la sesión
    /// Lugares que caen en la parte VISIBLE del mapa, de cualquier destino.
    /// Se rellena al terminar de mover o hacer zoom (estilo Airbnb).
    @State private var boundsPlaces: [Place] = []
    @State private var boundsTask: Task<Void, Never>? = nil
    /// Rectángulo ya pedido (con margen) y si vino recortado. Hacer zoom dentro
    /// de un área ya cargada no necesita red: los lugares ya están en memoria.
    @State private var fetchedBounds: SpotBounds? = nil

    init(route: Route, match: APIMatch? = nil, journey: APIJourney? = nil, unreadCount: Int = 0, destinationId: String? = nil, focusPlaceId: String? = nil, categoryFilter: String? = nil, focusFallback: Place? = nil) {
        self.categoryFilter = categoryFilter
        self.focusFallback = focusFallback
        self.route = route
        self.match = match
        self.journey = journey
        self.unreadCount = unreadCount
        self.destinationId = destinationId
        self.focusPlaceId = focusPlaceId
        // Si el destino no tiene spots curados, centrar el mapa en las coords explícitas
        // desde el inicio — sin esperar el delay de fitMap().
        if route.places.isEmpty, let center = route.explicitCenter {
            dlog("🗺️ [TripDetailView.init] places=0 explicitCenter=(\(center.latitude),\(center.longitude)) → camera centrada en destino")
            _camera = State(initialValue: .region(MKCoordinateRegion(
                center: center,
                span: MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012)
            )))
        } else {
            dlog("🗺️ [TripDetailView.init] places=\(route.places.count) centerLat=\(route.centerLat.map{String($0)} ?? "nil") → camera=.automatic")
            _camera = State(initialValue: .automatic)
        }
    }

    private let pageSize = 10
    private var isPlanning: Bool { tripStatus == "planning" }

    /// Presencia humana en el mapa — lo único que Google Maps no puede mostrar.
    private var buddyPresenceText: String? {
        guard let c = buddyCount else { return nil }
        if c <= 0 { return "Un buddy puede ayudarte si tienes una duda" }
        return c == 1
            ? "1 buddy aquí, listo si tienes una duda"
            : "\(c) buddies aquí, listos si tienes una duda"
    }

    /// Always read live places from routeStore so isCollected updates reflect instantly
    /// Los del destino + los que están en pantalla y no son del destino.
    ///
    /// Antes solo los del destino: los spots cuelgan de UN destino, así que el
    /// mapa de Breña salía vacío aunque Cafetería Rosal y El encanto están ahí
    /// (pertenecen a "Lima"). Los del destino van primero porque traen
    /// favoritos y stickers; los de pantalla completan.
    private var livePlaces: [Place] {
        let propios = routeStore.route.places
        let ids = Set(propios.map(\.id))
        let todos = propios + boundsPlaces.filter { !ids.contains($0.id) }
        guard let filtro = activeFilter else { return todos }
        return todos.filter { $0.categoryName == filtro }
    }
    /// Orden: favoritos primero, luego featured, luego alfabético
    private var sortedPlaces: [Place] {
        livePlaces.sorted { a, b in
            if a.isFavorite != b.isFavorite { return a.isFavorite }
            if a.featured   != b.featured   { return a.featured }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    /// Orden CONGELADO mientras la pantalla está abierta: marcar favorito no
    /// reordena en vivo (evita la sensación de que el lugar "desaparece").
    /// El orden favoritos-primero se recalcula al abrir / cambiar de destino.
    private var orderedPlaces: [Place] {
        guard !orderedIds.isEmpty else { return sortedPlaces }
        let byId = Dictionary(uniqueKeysWithValues: livePlaces.map { ($0.id, $0) })
        let known = orderedIds.compactMap { byId[$0] }
        let extras = livePlaces.filter { !orderedIds.contains($0.id) }   // recién llegados
        return known + extras
    }
    private func refreshOrder() { orderedIds = sortedPlaces.map(\.id) }

    private func loadRouteContext() async {
        // PRIMERO (Keyla, 23 Nov 2026: tardaba 1-2 s): antes esperaba favoritos y
        // el conteo de buddies de la red antes de mostrar el lugar.
        // Foco explícito (se abrió este mapa desde la tarjeta de UN lugar):
        // seleccionarlo y centrar ahí en vez de esperar el fitMap() genérico,
        // que encuadraría TODOS los pines del destino.
        if let focusPlaceId, selectedPlace == nil,
           let match = livePlaces.first(where: { $0.id.uuidString.caseInsensitiveCompare(focusPlaceId) == .orderedSame }) ?? focusFallback {
            await MainActor.run {
                withAnimation(.easeInOut) { selectedPlace = match }
                focusCamera(on: match)
                // Desde una lista o la búsqueda la ficha abre completa (diseño «Tienda Rosal»,
                // Keyla 1 Dic 2026); para ver el mapa se desliza abajo o se toca ⌄.
                DispatchQueue.main.async { withAnimation(Self.panelSpring) { detailExpanded = true } }
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { fitMap() }
        }

        if let jid = journey?.id { await routeStore.loadFavorites(journeyId: jid) }
        await MainActor.run { refreshOrder() }

        // /destinations/:id/context filtra por destination_ids — mismo criterio que Home.
        // Solo cuenta buddies que explícitamente atienden este destino.
        let destId = journey?.destinationId ?? journey?.destination?.id ?? destinationId
        if let destId {
            resolvedDestinationId = destId   // la pestaña "Buddies" del detalle lo necesita
            if let ctx = try? await APIClient.shared.fetchDestinationContext(id: destId) {
                await MainActor.run { buddyCount = ctx.buddies }
            }
        }

        // Deep-link desde chat: seleccionar lugar sugerido por el buddy
        if let dp = PlaceDeepLink.shared.consume() {
            await MainActor.run {
                let match = livePlaces.first { $0.name.localizedCaseInsensitiveCompare(dp.name) == .orderedSame }
                    ?? livePlaces.min(by: {
                        abs($0.latitude - dp.lat) + abs($0.longitude - dp.lng) <
                        abs($1.latitude - dp.lat) + abs($1.longitude - dp.lng)
                    })
                withAnimation(.easeInOut) { selectedPlace = match }
                let coord = match.map {
                    CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                } ?? CLLocationCoordinate2D(latitude: dp.lat, longitude: dp.lng)
                withAnimation(.easeInOut(duration: 0.6)) {
                    camera = .region(MKCoordinateRegion(
                        center: coord,
                        span: MKCoordinateSpan(latitudeDelta: 0.008, longitudeDelta: 0.008)
                    ))
                }
            }
        }

        guard let userId = Session.travelerId else { return }
        if let userStickers = try? await APIClient.shared.fetchUserStickers(travelerId: userId) {
            await routeStore.syncCollectedStickers(userStickers: userStickers)
        }
    }

    /// Lo que está cargado/visible ahora (ventana de paginación cliente)
    private var displayedPlaces: [Place] { Array(orderedPlaces.prefix(visibleCount)) }
    private var hasMorePlaces: Bool { visibleCount < livePlaces.count }

    /// Estado de favorito en vivo (selectedPlace es una copia que puede quedar stale)
    private func isFav(_ place: Place) -> Bool {
        routeStore.route.places.first(where: { $0.id == place.id })?.isFavorite ?? place.isFavorite
    }

    private func loadMore() {
        guard hasMorePlaces else { return }
        withAnimation(.easeInOut(duration: 0.3)) {
            visibleCount = min(visibleCount + pageSize, livePlaces.count)
        }
    }

    /// Alto del panel con la lista: título + carril de tarjetas, sin franja
    /// vacía debajo (antes 265 dejaba un hueco blanco al cerrar un lugar).
    private let sheetHeight: CGFloat = 238
    /// Alto del panel con el detalle de un lugar. Menos que sheetHeight porque
    /// ahí no hay tarjetas: nombre, presencia, pestañas y una fila de fotos.
    /// Es el alto de ese contenido, medido en pantalla; las pestañas más largas
    /// (Info, Buddies) se desplazan por dentro, como ya hacían.
    private let detalleHeight: CGFloat = PlaceGuideDetailSheet.minHeight
    private let contentHeight: CGFloat = 188
    /// La tab bar vuelve a FLOTAR sobre el contenido (cápsula, 19 Nov 2026):
    /// el panel se extiende por debajo de ella para que las fotos queden por
    /// encima de la cápsula y no tapadas.
    private let bottomClearance: CGFloat = 76
    /// Ya se mostró el lugar con el que se abrió el mapa (focusPlaceId). Al
    /// cerrarlo, el panel pasa al alto de la lista; sin esto se quedaba con el
    /// alto del detalle y dejaba una franja blanca bajo las tarjetas.
    @State private var focusHandled = false

    /// Alto actual del panel (lista o detalle). Lo usan el panel y el botón de
    /// "mi ubicación", que debe quedar siempre por encima del panel.
    private var panelHeight: CGFloat {
        if panelMinimized && !detailExpanded && !listExpanded { return Self.peekHeight + bottomClearance }
        if detailExpanded && selectedPlace != nil { return expandedHeight }
        if listExpanded && selectedPlace == nil { return expandedHeight }
        return (selectedPlace != nil || (focusPlaceId != nil && !focusHandled)
            ? detalleHeight : sheetHeight) + bottomClearance
    }

    /// Detalle de un lugar a pantalla casi completa (Keyla, 20 Nov 2026): se
    /// jala hacia arriba y tapa el mapa; hacia abajo vuelve al alto normal.
    @State private var detailExpanded = false
    /// Tercer alto, abajo del todo: solo el título, para ver el mapa entero
    /// (Keyla, 24 Nov 2026). Deslizar hacia abajo desde el alto normal.
    @State private var panelMinimized = false
    static let peekHeight: CGFloat = 56
    /// La lista "Lugares en esta zona" también se abre a pantalla completa
    /// (Keyla, 23 Nov 2026), igual que el detalle con sus productos.
    @State private var listExpanded = false
    @State private var listDraggedAt: Date? = nil
    @State private var listTopY: CGFloat = 0
    @State private var listDragAtTop: Bool? = nil
    @State private var listVerticalDrag = false
    private var listJustDragged: Bool { listDraggedAt.map { Date().timeIntervalSince($0) < 0.4 } ?? false }
    @State private var dragOffset: CGFloat = 0
    private var expandedHeight: CGFloat {
        let top = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.safeAreaInsets.top ?? 0
        // El panel termina por debajo del borde inferior (pasa bajo la tab
        // bar), así que se resta algo más para que la barrita quede bajo la isla.
        // Deja una franja de mapa con los botones ⌄ y ⋯ a la vista (diseño, 1 Dic 2026).
        return UIScreen.main.bounds.height - max(top, 54) - 100
    }

    /// Barrita para jalar: arriba abre todo, abajo vuelve. Tocarla alterna.
    private var grabber: some View {
        Capsule().fill(Color.border).frame(width: 40, height: 5)
            .frame(maxWidth: .infinity).frame(height: 30)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(Self.panelSpring) {
                if panelMinimized { panelMinimized = false; return }
                if selectedPlace == nil { listExpanded.toggle() } else { detailExpanded.toggle() }
            } }
            .highPriorityGesture(panelDrag)
            .accessibilityLabel(detailExpanded ? "Mostrar el mapa" : "Ver todo el lugar")
            .accessibilityAddTraits(.isButton)
    }

    /// Resorte del panel (Keyla, 23 Nov 2026: "más suave"). Mismo en toda la app.
    static let panelSpring = Animation.spring(response: 0.26, dampingFraction: 0.92)

    private var panelDrag: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { v in dragOffset = v.translation.height }
            .onEnded { v in endPanelDrag(v.predictedEndTranslation.height) }
    }

    private func endPanelDrag(_ predicted: CGFloat) {
        // Más sensible: basta un deslizar corto hacia arriba o abajo.
        withAnimation(Self.panelSpring) {
            let expanded = selectedPlace == nil ? listExpanded : detailExpanded
            if predicted < -30 {
                // Arriba: de mínimo a normal, de normal a completo.
                if panelMinimized { panelMinimized = false }
                else if selectedPlace == nil { listExpanded = true } else { detailExpanded = true }
            } else if predicted > 30 {
                // Abajo: de completo a normal, de normal a mínimo.
                if expanded {
                    if selectedPlace == nil { listExpanded = false } else { detailExpanded = false }
                } else { panelMinimized = true }
            }
            dragOffset = 0
        }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                mapView
                    .ignoresSafeArea()
                    .navigationDestination(item: $businessPage) { PlaceDestination(card: $0, source: .map) }

                backAndShareBar
                    .padding(.top, geo.safeAreaInsets.top + 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                bottomSection(geo: geo)
                    // Deslizar a la derecha sobre el panel de información vuelve
                    // atrás, como en el resto de la app (Keyla, 21 Nov 2026). Con
                    // .gesture (no simultáneo) las filas de fotos que se desplazan
                    // de lado siguen moviéndose sin volver.
                    // Simultáneo para que el contenido que se desplaza no se lo trague
                    // (auditoría, 29 Nov 2026: ya no volvía). Solo cuenta si empieza
                    // en la cabecera (barrita, nombre, pestañas), donde no hay filas
                    // de fotos que se mueven de lado.
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 25)
                            .onEnded { v in
                                let w = v.translation.width, h = v.translation.height
                                guard v.startLocation.y < 150 else { return }
                                if w > 90, w > abs(h) * 2 || v.predictedEndTranslation.width > 220 && w > abs(h) * 2 {
                                    Haptic.light(); dismiss()
                                }
                            }
                    )
            }
            .ignoresSafeArea(edges: .top)
        }
        .tracksScreen(.map)
        // Oculta la barra pero CONSERVA el swipe-back desde el borde (a diferencia
        // de navigationBarHidden, que lo desactiva).
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .onAppear {
            tripStatus = journey?.status ?? "active"
            Task { await loadRouteContext() }
        }
        // Abierto para UN negocio que aún no estaba cargado: se elige en cuanto llega.
        .onChange(of: livePlaces.count) { _, _ in
            guard let focusPlaceId else { return }
            if selectedPlace == nil, !focusHandled { Task { await loadRouteContext() }; return }
            // Se abrió con los datos de la tarjeta: al llegar el lugar completo, se cambia por él.
            if let sel = selectedPlace, sel.id.uuidString.caseInsensitiveCompare(focusPlaceId) == .orderedSame,
               let real = livePlaces.first(where: { $0.id == sel.id }), sel.description.isEmpty, !real.description.isEmpty {
                selectedPlace = real
            }
        }
        .onChange(of: routeStore.route.id) { _, _ in
            // Nuevo destino cargado por RouteStore: resetear todo el estado dependiente
            // y recargar en lugar de depender de onAppear que no re-dispara en reuso de vista.
            visibleCount = 10
            buddyCount = nil
            refreshOrder()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { fitMap() }
            Task { await loadRouteContext() }
        }
        .sheet(isPresented: $showChat) {
            if let match, let journey {
                BuddyChatView(match: match, journey: journey).equatable()
            }
        }
        .sheet(isPresented: $showContactar) {
            if let journey {
                ContactarBuddyView(journey: journey)
            }
        }
        .fullScreenCover(isPresented: $showQRScanner) {
            QRScannerView(
                onDismiss: { showQRScanner = false },
                onUnlocked: { stickerId in routeStore.markStickerCollected(stickerId: stickerId) }
            )
        }
    }

    // MARK: – Map

    private struct PinItem { let key: String; let place: Place }
    /// Zoom actual del mapa: para saber qué pines se tapan con el elegido.
    @State private var mapSpan: MKCoordinateSpan? = nil
    private var pinOrder: [PinItem] {
        let sel = selectedPlace?.id
        // También cambia cuando llegan más lugares: MapKit pone los nuevos encima.
        let tag = (sel?.uuidString ?? "none") + "-\(orderedPlaces.count)"
        // MapKit dibuja encima el pin más al sur, sin forma de cambiarlo en SwiftUI:
        // con un lugar elegido se ocultan los pines que lo taparían (Keyla, 26 Nov 2026).
        let overlaps: (Place) -> Bool = { p in
            guard let s = self.selectedPlace, let span = self.mapSpan else { return false }
            let dLat = abs(p.latitude - s.latitude) / span.latitudeDelta * 874
            let dLng = abs(p.longitude - s.longitude) / span.longitudeDelta * 402
            return dLat < 52 && dLng < 52
        }
        let rest = orderedPlaces.filter { $0.id != sel && !overlaps($0) }.sorted { !$0.featured && $1.featured }
        let chosen = orderedPlaces.filter { $0.id == sel }
        return (rest + chosen).map { PinItem(key: "\($0.id.uuidString)|\(tag)", place: $0) }
    }

    private var mapView: some View {
        // El mapa compartido de la app (BuddyMap): Google Maps, o Apple Maps sin clave.
        // El elegido va al final de `pinOrder`: queda encima de los demás.
        BuddyMap(
            camera: $camera,
            pins: pinOrder.map { item in
                BuddyMapPin(id: item.place.id.uuidString, coordinate: item.place.coordinate,
                            accessibilityLabel: item.place.featured ? "\(item.place.name), recomendado" : item.place.name,
                            anchor: item.place.featured ? .center : .bottom) { selected in
                    RecommendationPin(place: item.place, isSelected: selected)
                }
            },
            selectedId: selectedPlace?.id.uuidString,
            onTapPin: { id in
                guard let place = pinOrder.first(where: { $0.place.id.uuidString == id })?.place else { return }
                Haptic.select()
                if openBusinessPage(place) { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    selectedPlace = selectedPlace?.id == place.id ? nil : place
                }
            },
            onTapEmpty: {
                if selectedPlace != nil {
                    withAnimation(.easeInOut(duration: 0.2)) { selectedPlace = nil }
                }
            },
            // Al TERMINAR de mover o hacer zoom: pedir lo que hay en pantalla.
            onCameraIdle: { region in
                mapSpan = region.span
                loadSpotsInBounds(region: region)
            }
        )
        .ignoresSafeArea()
        .overlay(alignment: .bottomTrailing) {
            VStack(spacing: 10) {
                MapIconButton(icon: "location.fill") { centerOnUser() }
                    .glassRounded(14)
                    .mapControlShadow()

                // buddyActive solo true cuando hay confirmación explícita (buddyCount > 0, match activo o mensajes sin leer).
                // Mientras buddyCount es nil (cargando) → deshabilitado por defecto para evitar tap prematuro.
                let buddyActive = (buddyCount ?? 0) > 0 || match != nil || unreadCount > 0
                // Villa Rica V1: solo "mi ubicación". Buddy y QR quedan en el
                // código, ocultos, hasta que vuelvan a tener sentido.
                if HomeRowsView.showsBuddyTools {
                VStack(spacing: 0) {
                    ZStack(alignment: .topTrailing) {
                        MapIconButton(icon: "person.wave.2.fill") {
                            if match != nil { showChat = true }
                            else if journey != nil { showContactar = true }
                        }
                        .disabled(!buddyActive)
                        .opacity(buddyActive ? 1 : 0.38)
                        .grayscale(buddyActive ? 0 : 1)
                        .accessibilityHidden(!buddyActive)
                        if unreadCount > 0 {
                            Text("\(min(unreadCount, 99))")
                                .buddyFont(11, .bold)
                                .foregroundStyle(.white)
                                .padding(.horizontal, unreadCount > 9 ? 4 : 0)
                                .frame(minWidth: 17, minHeight: 17)
                                .background(Color.errorRed)
                                .clipShape(Capsule())
                                .offset(x: 5, y: -5)
                        }
                    }
                    if !isPlanning {
                        Divider().padding(.horizontal, 8).opacity(0.2)
                        MapIconButton(icon: "qrcode") { showQRScanner = true }
                    }
                }
                .frame(width: 44)
                .glassRounded(14)
                .mapControlShadow()
                }
            }
            .frame(width: 44)
            .padding(.trailing, 16)
            .padding(.bottom, panelHeight + 52)
            // Con el detalle abierto a pantalla completa no hay mapa que ubicar.
            .opacity(panelHeight == expandedHeight ? 0 : 1)
            .animation(Self.panelSpring, value: panelHeight)
        }
    }

    // MARK: – Header

    private var backAndShareBar: some View {
        HStack {
            // Ficha completa: ⌄ baja la ficha y muestra el mapa (diseño, 1 Dic 2026).
            // A media altura: ‹ vuelve atrás.
            if detailExpanded && selectedPlace != nil {
                Button { withAnimation(Self.panelSpring) { detailExpanded = false } } label: {
                    Image(systemName: "chevron.down")
                        .buddyFont(16, .bold)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(GlassCircleButtonStyle())
                .accessibilityLabel("Ver el mapa")
            } else {
            Button { Haptic.light(); dismiss() } label: {
                Image(systemName: "chevron.left")
                    .buddyFont(16, .bold)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(BackHitAreaStyle())
            .accessibilityLabel("Volver")
            }

            Spacer()

            // Al ver un lugar (sin trip propio) el «•••» solo repetía Compartir, que ya está
            // en Información: se quita (Keyla, 2 Dic 2026). Queda para cancelar tu trip.
            if journey != nil {
            Menu {
                Button {
                    let destName = journey?.destination?.name ?? route.title
                    let text = "Estoy explorando \(destName) con Buddy 🗺️"
                    shareItem = URL(string: "https://buddy.app")
                    let av = UIActivityViewController(activityItems: [text], applicationActivities: nil)
                    if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                       let root = scene.windows.first?.rootViewController {
                        root.present(av, animated: true)
                    }
                } label: {
                    Label("Compartir", systemImage: "square.and.arrow.up")
                }

                // Solo tiene sentido cancelar TU trip — al browsear un lugar de
                // la comunidad (sin journey propio) no hay nada que cancelar.
                if journey != nil {
                    Divider()

                    Button(role: .destructive) {
                        showCancelConfirm = true
                    } label: {
                        Label("Cancelar publicación", systemImage: "xmark.circle")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .buddyFont(16, .semibold)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(GlassCircleButtonStyle())
            }
        }
        .padding(.horizontal, 16)
        .confirmationDialog(
            "¿Cancelar tu publicación a \(journey?.destination?.name ?? route.title)?",
            isPresented: $showCancelConfirm,
            titleVisibility: .visible
        ) {
            Button("Cancelar publicación", role: .destructive) {
                Task {
                    if let id = journey?.id {
                        try? await APIClient.shared.cancelJourney(journeyId: id)
                    }
                    await MainActor.run {
                        routeStore.reset()
                        NotificationCenter.default.post(name: .journeyCancelled, object: journey?.id)
                        dismiss()
                    }
                }
            }
            Button("No cancelar", role: .cancel) {}
        } message: {
            Text("Esta acción no se puede deshacer.")
        }
        // Cómo llegar — universal links: abren la app nativa si está instalada,
        // o el navegador si no. Sin necesidad de LSApplicationQueriesSchemes.
        .confirmationDialog(
            "Cómo llegar a \(navigationTarget?.name ?? "")",
            isPresented: Binding(
                get: { navigationTarget != nil },
                set: { if !$0 { navigationTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            // La ficha del lugar (no una ruta): solo si el spot está vinculado a
            // un Google Place ID. Sin vínculo la opción no aparece.
            if GoogleMapsLink.openableURL(navigationTarget?.googleMapsUrl) != nil {
                Button("Ver ficha en Google Maps") { openGoogleMapsListing() }
            }
            Button("Google Maps") { openInGoogleMaps() }
            Button("Waze") { openInWaze() }
            Button("Apple Maps") { openInAppleMaps() }
            Button("Cancelar", role: .cancel) { navigationTarget = nil }
        }
    }

    // MARK: – Navegación externa (Google Maps / Waze / Apple Maps)

    private func openInGoogleMaps() {
        guard let p = navigationTarget else {
            dlog("🧭 [ComoLlegar] googleMaps — navigationTarget=nil, no se abre nada")
            return
        }
        let url = URL(string: "https://www.google.com/maps/dir/?api=1&destination=\(p.latitude),\(p.longitude)&travelmode=driving")!
        Telemetry.track(.directionsOpened(placeId: p.id.uuidString.lowercased()))
        dlog("🧭 [ComoLlegar] googleMaps → place=\(p.name) lat=\(p.latitude) lng=\(p.longitude)")
        dlog("🧭 [ComoLlegar] googleMaps URL: \(url.absoluteString)")
        UIApplication.shared.open(url) { ok in
            dlog(ok ? "🧭 [ComoLlegar] googleMaps ✅ abierto" : "🧭 [ComoLlegar] googleMaps ❌ open falló")
        }
    }

    private func openGoogleMapsListing() {
        guard let p = navigationTarget else {
            dlog("🧭 [ComoLlegar] fichaGoogle — navigationTarget=nil, no se abre nada")
            return
        }
        guard let url = GoogleMapsLink.openableURL(p.googleMapsUrl) else {
            dlog("🧭 [ComoLlegar] fichaGoogle — \(p.name) sin ficha vinculada (o URL no válida), no se abre nada")
            return
        }
        dlog("🧭 [ComoLlegar] fichaGoogle → place=\(p.name) URL: \(url.absoluteString)")
        UIApplication.shared.open(url) { ok in
            dlog(ok ? "🧭 [ComoLlegar] fichaGoogle ✅ abierto" : "🧭 [ComoLlegar] fichaGoogle ❌ open falló")
        }
    }

    private func openInWaze() {
        guard let p = navigationTarget else {
            dlog("🧭 [ComoLlegar] waze — navigationTarget=nil, no se abre nada")
            return
        }
        let url = URL(string: "https://waze.com/ul?ll=\(p.latitude),\(p.longitude)&navigate=yes")!
        Telemetry.track(.directionsOpened(placeId: p.id.uuidString.lowercased()))
        dlog("🧭 [ComoLlegar] waze → place=\(p.name) lat=\(p.latitude) lng=\(p.longitude)")
        dlog("🧭 [ComoLlegar] waze URL: \(url.absoluteString)")
        UIApplication.shared.open(url) { ok in
            dlog(ok ? "🧭 [ComoLlegar] waze ✅ abierto" : "🧭 [ComoLlegar] waze ❌ open falló")
        }
    }

    private func openInAppleMaps() {
        guard let p = navigationTarget else {
            dlog("🧭 [ComoLlegar] appleMaps — navigationTarget=nil, no se abre nada")
            return
        }
        let name = p.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? p.name
        let url = URL(string: "https://maps.apple.com/?daddr=\(p.latitude),\(p.longitude)&q=\(name)")!
        Telemetry.track(.directionsOpened(placeId: p.id.uuidString.lowercased()))
        dlog("🧭 [ComoLlegar] appleMaps → place=\(p.name) lat=\(p.latitude) lng=\(p.longitude)")
        dlog("🧭 [ComoLlegar] appleMaps URL: \(url.absoluteString)")
        UIApplication.shared.open(url) { ok in
            dlog(ok ? "🧭 [ComoLlegar] appleMaps ✅ abierto" : "🧭 [ComoLlegar] appleMaps ❌ open falló")
        }
    }

    // MARK: – Bottom panel

    @ViewBuilder
    private func bottomSection(geo: GeometryProxy) -> some View {
        VStack(spacing: 0) {
            if let place = selectedPlace {
                grabber
                    .padding(.bottom, -14)
                // Mismo panel, contenido reemplazado — nada se levanta encima
                // del mapa. Antes esto abría un .sheet modal; se sentía como
                // una interrupción en vez de una respuesta a tocar el lugar.
                PlaceGuideDetailSheet(
                    place: place,
                    destinationId: resolvedDestinationId,
                    buddyPresenceText: buddyPresenceText,
                    isFavorite: isFav(place),
                    onToggleFavorite: {
                        if let jid = journey?.id { routeStore.toggleFavorite(placeId: place.id, journeyId: jid) }
                    },
                    onNavigate: { navigationTarget = place },
                    onClose: {
                        // Abierto para UN negocio: ⌄ vuelve a donde estaba, no a «Lugares en esta zona».
                        if focusPlaceId != nil { dismiss(); return }
                        withAnimation(.easeInOut(duration: 0.2)) { selectedPlace = nil; detailExpanded = false }
                    },
                    expanded: detailExpanded,
                    // Sin X (Keyla, 23 Nov 2026): la pantalla ya tiene su botón de
                    // volver arriba; un solo cierre. Tocar el pin de nuevo lo suelta.
                    showsClose: false,
                    onPanelDrag: { dragOffset = $0 },
                    onPanelDragEnd: { endPanelDrag($0) }
                )
            } else {
            grabber
                .padding(.bottom, -14)
            VStack(spacing: 0) {
            // Presencia humana — el corazón de Buddy, antes que los lugares
            if HomeRowsView.showsBuddyTools, let presence = buddyPresenceText {
                HStack(spacing: 7) {
                    Circle().fill(Color.onlineGreen).frame(width: 7, height: 7)
                    Text(presence)
                        .buddyFont(13, .semibold)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
            }

            if livePlaces.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    // — Título + descripción
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Sin explorar aún")
                            .font(BT.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Nadie ha agregado recomendaciones aquí todavía. La guía de este lugar la construye su comunidad.")
                            .font(BT.caption1)
                            .foregroundStyle(Color.inkMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)

                    // — Separador
                    Divider()
                        .padding(.horizontal, 20)
                        .padding(.top, 14)

                    // — Fila accionable estilo Apple Maps (herramienta de buddies)
                    if HomeRowsView.showsBuddyTools {
                    Button {
                        router.switchTo(.yo)
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(Color.teal.opacity(0.12))
                                    .frame(width: 36, height: 36)
                                Image(systemName: "person.badge.plus")
                                    .buddyFont(15, .medium)
                                    .foregroundStyle(Color.teal)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Ser el primer buddy aquí")
                                    .font(BT.footnoteBold)
                                    .foregroundStyle(.primary)
                                Text("Ayuda a viajeros y construye esta guía")
                                    .buddyFont(11)
                                    .foregroundStyle(Color.inkMuted)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .buddyFont(12, .semibold)
                                .foregroundStyle(Color.inkMuted.opacity(0.6))
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    }
                }
            } else {
                // Mismo encabezado que las secciones de Inicio.
                HStack(alignment: .center, spacing: 12) {
                    if let filtro = activeFilter {
                        CategoryGlyph(category: filtro, size: 22)
                            .frame(width: 38, height: 38)
                            .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 11))
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(activeFilter ?? "Lugares en esta zona")
                            .font(.system(.title3).weight(.bold))
                            .foregroundStyle(Color.ink)
                            .lineLimit(1)
                            .accessibilityAddTraits(.isHeader)
                        Text(activeFilter == nil
                             ? "Toca uno para ver fotos e información"
                             : (livePlaces.count == 1 ? "1 lugar en el mapa" : "\(livePlaces.count) lugares en el mapa"))
                            .font(BT.footnote)
                            .foregroundStyle(Color.inkMuted)
                    }
                    Spacer(minLength: 8)
                    if activeFilter != nil {
                        Button {
                            Haptic.select()
                            withAnimation(.easeInOut(duration: 0.2)) { filterCleared = true }
                        } label: {
                            Text("Ver todos")
                                .font(BT.footnoteBold)
                                .foregroundStyle(Color.brand)
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background(Color.sageTint, in: Capsule())
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable)
                        .accessibilityLabel("Ver todos los lugares")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 10)
            }

            }
            // Todo el encabezado mueve el panel, como en el detalle del lugar.
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .onChanged { v in
                    listDraggedAt = Date()
                    dragOffset = v.translation.height
                }
                .onEnded { v in listDraggedAt = Date(); endPanelDrag(v.predictedEndTranslation.height) })

            if listExpanded { placesGrid } else { cardScroll }
            }
        }
        // Glass más alto: el contenido (top-aligned) sube sobre la tab bar y el
        // glass sobrante queda detrás de ella → panel flush, sin hueco de mapa.
        //
        // Con la lista de lugares el alto es fijo (las tarjetas siempre miden
        // lo mismo). Con el detalle de un lugar es un TOPE: el panel mide lo
        // que ocupa su contenido y no más, así una pestaña con una sola fila
        // de fotos no deja una franja vacía debajo. Si el contenido pasa del
        // tope, el scroll de adentro se encarga.
        // Abierto desde la tarjeta de UN lugar (focusPlaceId), el panel nace ya
        // con el alto del detalle aunque el lugar tarde un instante en
        // resolverse: si no, el panel aparecía con el alto de la lista y un
        // segundo después bajaba a su sitio.
        .frame(
            width: geo.size.width,
            // Mientras se jala, el panel sigue al dedo (sin pasarse de los topes).
            height: selectedPlace == nil
                ? min(expandedHeight, max(Self.peekHeight + bottomClearance, panelHeight - dragOffset))
                : min(expandedHeight, max(Self.peekHeight + bottomClearance, panelHeight - dragOffset)),
            alignment: .top,
        )

        // Superficie blanca sólida con esquinas superiores redondeadas, como las
        // tarjetas de Inicio: el mapa ya no se transparenta detrás del texto.
        // En el alto mínimo solo se ve la barrita y el título con "Cómo
        // llegar": las pestañas y las fotos se esconden (Keyla, 24 Nov 2026).
        .mask(alignment: .top) {
            Rectangle().frame(height: panelMinimized && dragOffset == 0 ? 104 : 4000)
        }
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22)
                .fill(Color.surface)
                .shadow(color: .black.opacity(0.08), radius: 12, y: -2)
                .ignoresSafeArea(edges: .bottom)
        )
        .animation(.easeInOut(duration: 0.25), value: selectedPlace?.id)
        .onChange(of: selectedPlace?.id) { _, id in
            // Si el panel está al mínimo, sigue al mínimo al tocar otro lugar (Keyla, 24 Nov 2026).
            if id != nil { focusHandled = true; listExpanded = false } else { detailExpanded = false }
        }
    }

    // MARK: – Card scroll

    private var cardScroll: some View {
        // Cerrado: solo dos tarjetas fijas, sin fila que se mueva de lado
        // (Keyla, 23 Nov 2026: "para evitar movimientos raros"). Las demás se
        // ven deslizando el panel hacia arriba.
        HStack(spacing: 10) {
            ForEach(Array(orderedPlaces.prefix(2).enumerated()), id: \.element.id) { i, place in
                Button { selectPlace(place) } label: { placeCard(place, i) }
                    .buttonStyle(.pressable)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.bottom, 4)
        .frame(height: contentHeight)
        .contentShape(Rectangle())
        // Cerrado: deslizar hacia arriba sobre las tarjetas abre el panel;
        // la fila no se mueve de lado mientras tanto.
        .simultaneousGesture(DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { v in
                guard abs(v.translation.height) > abs(v.translation.width) * 1.3 else { return }
                if abs(v.translation.height) > 6 { listVerticalDrag = true }
                if abs(v.translation.height) > 8 { listDraggedAt = Date() }
                dragOffset = v.translation.height
            }
            .onEnded { v in
                let vertical = listVerticalDrag
                listVerticalDrag = false
                if abs(v.translation.height) > 8 { listDraggedAt = Date() }
                guard vertical else { withAnimation(Self.panelSpring) { dragOffset = 0 }; return }
                endPanelDrag(v.predictedEndTranslation.height)
            })
    }

    /// Un negocio (no un lugar turístico) abre BusinessPageView en vez del panel.
    private func openBusinessPage(_ place: Place) -> Bool {
        guard businessEditCtx == nil,
              !HomeRowsView.touristCategories.contains(place.categoryName ?? ""),
              let card = APIPlaceCard.minimal(id: place.id.uuidString, name: place.name, category: place.categoryName,
                                              coverUrl: place.coverUrl, lat: place.latitude, lng: place.longitude,
                                              destinationId: resolvedDestinationId ?? destinationId)
        else { return false }
        businessPage = card
        return true
    }

    private func selectPlace(_ place: Place) {
        guard !listJustDragged else { return }
        Haptic.select()
        if openBusinessPage(place) { return }
        withAnimation(Self.panelSpring) { listExpanded = false }
        withAnimation(.easeInOut(duration: 0.2)) { selectedPlace = place }
        withAnimation(.easeInOut(duration: 0.5)) {
            camera = .region(MKCoordinateRegion(
                center: place.coordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004)
            ))
        }
    }

    private func placeCard(_ place: Place, _ i: Int) -> some View {
        PlacePhotoCard(place: place, index: i,
                       isFavorite: isFav(place),
                       onToggleFavorite: {
                           if let jid = journey?.id {
                               routeStore.toggleFavorite(placeId: place.id, journeyId: jid)
                           }
                       })
    }

    /// Abierta: todos los lugares en cuadrícula, con el mismo tamaño de tarjeta
    /// que en la fila. Arriba del todo, jalar hacia abajo la cierra.
    private var placesGrid: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(PlacePhotoCard.width), spacing: 10, alignment: .top), count: 2),
                      spacing: 12) {
                ForEach(Array(orderedPlaces.enumerated()), id: \.element.id) { i, place in
                    Button { selectPlace(place) } label: { placeCard(place, i) }
                        .buttonStyle(.pressable)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.bottom, bottomClearance + 40)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("placesGrid")).minY } action: { listTopY = $0 }
            // Sin rebote arriba (Keyla, 23 Nov 2026): si el contenido se estira
            // hacia abajo, se queda en su sitio; lo que se mueve es el panel.
            .visualEffect { content, proxy in
                content.offset(y: -max(0, proxy.frame(in: .named("placesGrid")).minY))
            }
        }
        .coordinateSpace(name: "placesGrid")
        .scrollBounceBehavior(.basedOnSize)
        .simultaneousGesture(DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { v in
                if listDragAtTop == nil { listDragAtTop = listTopY >= -2 }
                if abs(v.translation.height) > 8 { listDraggedAt = Date() }
                // Arriba del todo y jalando hacia abajo: el panel sigue al dedo
                // en vez de rebotar el contenido (Keyla, 23 Nov 2026).
                if listDragAtTop == true { dragOffset = max(0, v.translation.height) }
            }
            .onEnded { v in
                let atTop = listDragAtTop ?? true
                listDragAtTop = nil
                if abs(v.translation.height) > 8 { listDraggedAt = Date() }
                if atTop, v.translation.height > 0 {
                    endPanelDrag(v.predictedEndTranslation.height)
                } else if dragOffset != 0 {
                    withAnimation(Self.panelSpring) { dragOffset = 0 }
                }
            })
    }

    private var loadMoreCard: some View {
        Button { Haptic.select(); loadMore() } label: {
            VStack(spacing: 8) {
                Image(systemName: "arrow.right.circle.fill")
                    .buddyFont(26, .regular)
                    .foregroundStyle(Color.teal)
                Text("Ver más")
                    .buddyFont(12, .semibold)
                    .foregroundStyle(Color.teal)
                Text(livePlaces.count - visibleCount == 1
                     ? "1 lugar" : "\(livePlaces.count - visibleCount) lugares")
                    .buddyFont(10)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 96)
            .frame(maxHeight: .infinity)
            .background(Color.teal.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.teal.opacity(0.2), lineWidth: 1))
        }
        .buttonStyle(.pressable)
        .frame(height: 90)
        // Carga automática al deslizar el rail hasta el final
        .onAppear { loadMore() }
    }

    // MARK: – Fit map

    // Centers on the trip's places. Uses destination radius as the max span
    // so pins are never shown more zoomed-out than the zone itself.
    /// Pide los lugares del rectángulo visible. Espera 350 ms y cancela la
    /// petición anterior: al arrastrar y soltar varias veces seguidas, solo
    /// la última posición llega a la red.
    private func loadSpotsInBounds(region: MKCoordinateRegion) {
        let visible = SpotBounds(region: region, scale: 1)
        // Zoom o arrastre DENTRO de lo ya cargado: nada que pedir. Antes cada
        // pellizco pedía otra vez el mismo sitio y cancelaba el anterior — la
        // mayoría de las peticiones de los logs acababan en "cancelled".
        if let ya = fetchedBounds, !ya.truncated, ya.contains(visible) {
            return
        }
        boundsTask?.cancel()
        boundsTask = Task {
            // 600 ms: un pellizco continuo manda varios "onEnd" seguidos.
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            // Se pide el DOBLE de lo visible: el siguiente arrastre o zoom
            // corto cae dentro y no vuelve a la red.
            let pedido = SpotBounds(region: region, scale: 2)
            do {
                let res = try await APIClient.shared.fetchSpotsInBounds(
                    minLat: pedido.minLat, minLng: pedido.minLng,
                    maxLat: pedido.maxLat, maxLng: pedido.maxLng
                )
                guard !Task.isCancelled else { return }
                // Muy alejado: se conservan los que ya había en vez de vaciar.
                if res.tooWide == true { return }
                let nuevos = res.spots.map(\.asPlace)
                await MainActor.run {
                    fetchedBounds = SpotBounds(minLat: pedido.minLat, minLng: pedido.minLng,
                                               maxLat: pedido.maxLat, maxLng: pedido.maxLng,
                                               truncated: res.truncated == true)
                    // Sin animación y solo si cambió algo: reasignar la misma
                    // lista redibujaba todos los pins del mapa.
                    if nuevos.map(\.id) != boundsPlaces.map(\.id) {
                        boundsPlaces = nuevos
                    }
                }
                dlog("🗺️ [TripDetailView] en pantalla: \(nuevos.count) lugar(es) — \(nuevos.prefix(5).map(\.name).joined(separator: ", "))")
            } catch is CancellationError {
                // Reemplazada por un gesto más nuevo: no es un fallo.
            } catch let e as URLError where e.code == .cancelled {
                // Idem, cancelada a nivel de red.
            } catch {
                // Un fallo conserva los pins de antes: no dejar el mapa vacío.
                dlog("🗺️ [TripDetailView] spotsInBounds falló (\(error.localizedDescription)) — conservo \(boundsPlaces.count)")
            }
        }
    }

    private func fitMap() {
        // Encuadra los lugares cargados (primer lote en la carga inicial)
        let coords = displayedPlaces.map(\.coordinate)
        dlog("🗺️ [fitMap] places=\(livePlaces.count) displayed=\(displayedPlaces.count) route.center=\(route.centerLat.map{String($0)} ?? "nil") routeStore.center=\(routeStore.route.centerLat.map{String($0)} ?? "nil")")
        if coords.isEmpty {
            // Sin spots: centrar en la coordenada explícita. Preferir `route` (prop del view)
            // sobre `routeStore.route` porque este puede ser .placeholder si onChange dispara
            // antes de que termine el fetch.
            let center = route.explicitCenter ?? routeStore.route.explicitCenter
            dlog("🗺️ [fitMap] sin places → center=\(center.map { "(\($0.latitude),\($0.longitude))" } ?? "NIL — mapa no se mueve")")
            if let center {
                withAnimation(.easeInOut(duration: 0.6)) {
                    camera = .region(MKCoordinateRegion(
                        center: center,
                        span: MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012)
                    ))
                }
            }
            return
        }

        // 1° lat ≈ 111 km — radius as cap so we never zoom out past the zone
        let radiusKm  = Double(routeStore.route.radiusMeters ?? 5000) / 1000.0
        let maxDeg    = (radiusKm / 111.0) * 2.4   // full diameter + 20 % padding

        // Encuadre centrado donde están la mayoría de lugares: la mediana no se
        // deja arrastrar por un lugar lejano, que antes empujaba los pines hacia
        // arriba del mapa (Keyla, 24 Nov 2026). Los lugares fuera de la zona no
        // cuentan para el encuadre (siguen en el mapa).
        let lats = coords.map(\.latitude).sorted(), lons = coords.map(\.longitude).sorted()
        let midLat = lats[lats.count / 2], midLon = lons[lons.count / 2]
        let near = coords.filter { abs($0.latitude - midLat) <= maxDeg / 2 && abs($0.longitude - midLon) <= maxDeg / 2 }
        let fit = near.isEmpty ? coords : near
        let minLat = fit.map(\.latitude).min()!
        let maxLat = fit.map(\.latitude).max()!
        let minLon = fit.map(\.longitude).min()!
        let maxLon = fit.map(\.longitude).max()!

        // Fit actual pins with padding, capped at zone diameter
        let rawLat = (maxLat - minLat) * 1.6
        let rawLon = (maxLon - minLon) * 1.6
        let latDelta = min(max(rawLat, 0.015), maxDeg)
        let lonDelta = min(max(rawLon, 0.015), maxDeg)

        let sheetFraction = sheetHeight / UIScreen.main.bounds.height
        let centerLat = (minLat + maxLat) / 2 - latDelta * sheetFraction / 2

        camera = .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerLat, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)
        ))
    }

    /// Centra el lugar en la parte VISIBLE del mapa, sobre el panel. Solo al
    /// abrirlo desde Inicio (Keyla, 23 Nov 2026: "just the first time").
    private func focusCamera(on place: Place, span: Double = 0.008) {
        let screenH = UIScreen.main.bounds.height
        let panelH = detalleHeight + bottomClearance
        // El centro del mapa baja la mitad del panel: el pin sube a la mitad del hueco libre.
        let shift = span * (panelH / screenH) / 2
        withAnimation(.easeInOut(duration: 0.6)) {
            camera = .region(MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: place.latitude - shift, longitude: place.longitude),
                span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)
            ))
        }
    }

    // The location button — centers on user's physical position
    private func centerOnUser() {
        if let coord = locationService.userLocation?.coordinate {
            withAnimation(.easeInOut(duration: 0.6)) {
                camera = .region(MKCoordinateRegion(
                    center: coord,
                    span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
                ))
            }
        }
    }
}

// MARK: – DESTINATION PIN (pioneer: sin spots curados)

// MARK: – RECOMMENDATION PIN
// Jerarquía por fuerza de recomendación (no por sticker):
//   • Featured  → píldora con glifo + nombre SIEMPRE visible (top de la comunidad)
//   • Estándar  → pin circular con glifo de categoría; nombre solo al seleccionar
//   • Recuerdo desbloqueado → acento secundario (check sand), nunca el pin entero

struct RecommendationPin: View {
    let place: Place
    let isSelected: Bool

    /// El icono de su categoría cuando el lugar lo trae; si no, el genérico de
    /// la categoría gruesa. Sin esto todos los pines eran el mismo: place_type
    /// casi nunca llega y todo caía en "cultura" (las columnas).
    private var glyph: String {
        if let n = place.categoryName { return CategoryIcon.symbol(for: n) }
        return place.categoryIcon ?? place.category.symbol
    }

    var body: some View {
        if place.featured {
            featuredPin
        } else {
            standardPin
        }
    }

    // ── Featured: píldora etiquetada ───────────────
    private var featuredPin: some View {
        HStack(spacing: 5) {
            Image(systemName: glyph)
                .buddyFont(12, .bold)
            Text(place.name)
                .buddyFont(12, .semibold)
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.leading, 9)
        .padding(.trailing, 12)
        .padding(.vertical, 7)
        .background(
            Capsule()
                .fill(Color.teal)
                .overlay(Capsule().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                .shadow(color: Color.teal.opacity(0.35), radius: isSelected ? 10 : 5, y: 2)
        )
        .overlay(alignment: .topTrailing) { if place.isCollected { collectedBadge } }
        .scaleEffect(isSelected ? 1.08 : 1)
        .animation(.spring(response: 0.3), value: isSelected)
        .fixedSize()
    }

    // ── Estándar: pin circular con glifo ───────────
    private var standardPin: some View {
        // Pin del rediseño (Keyla, 1 Dic 2026): gota verde, ícono blanco, semilla
        // terracota; elegido, terracota y con su nombre encima.
        BuddyDropPin(symbol: glyph, selected: isSelected, label: place.name)
            .overlay(alignment: .topTrailing) { if place.isCollected { collectedBadge } }
    }

    // ── Acento secundario: recuerdo desbloqueado ───
    private var collectedBadge: some View {
        Image(systemName: "checkmark.circle.fill")
            .buddyFont(13, .bold)
            .foregroundStyle(Color.sand)
            .background(Circle().fill(.white).frame(width: 12, height: 12))
            .offset(x: 4, y: -4)
    }
}

// MARK: – PLACE PHOTO CARD

/// Tarjeta del carrusel de lugares del mapa. Sin corazón ni "Por visitar": el
/// estado de visita lo cuenta la línea teal sobre la foto, y el favorito ya no
/// se marca desde la app (ver la cabecera de la ficha del lugar).
struct PlacePhotoCard: View {
    let place: Place
    let index: Int
    var isFavorite: Bool = false
    var onToggleFavorite: () -> Void = {}
    /// Dos tarjetas llenan el ancho de la pantalla (Keyla, 23 Nov 2026).
    static var width: CGFloat { floor((UIScreen.main.bounds.width - 40 - 10) / 2) }

    /// La foto sube de 90 a 115: sin la línea de "Por visitar" la tarjeta media
    /// menos que el alto del carril (160) y quedaba una franja vacía debajo del
    /// nombre. 115 + la banda del texto llena justo la fila.
    private let fotoAlto: CGFloat = 115

    private let palettes: [[Color]] = [
        [Color(hex: "4A2820"), Color(hex: "6E3B2D")],
        [Color(hex: "3D2B1A"), Color(hex: "6B4226")],
        [Color(hex: "4A3D35"), Color(hex: "7A6558")],
        [Color(hex: "5C3E1A"), Color(hex: "8B6428")],
    ]

    /// Mismo estilo que las tarjetas de Inicio (HomePlaceCard): foto 4:3,
    /// nombre y la categoría con su ícono en un pie blanco. Sin "Top": no hay
    /// rankings en Villa Rica.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CachedImage(urlString: place.coverUrl) { img in
                img.resizable().scaledToFill()
            } placeholder: { Color.groupedBg }
            .frame(width: Self.width, height: 140)
            .clipped()

            VStack(alignment: .leading, spacing: 3) {
                Text(place.name)
                    .font(BT.footnoteBold)
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                if let cat = place.categoryName {
                    HStack(spacing: 5) {
                        CategoryGlyph(category: cat, size: 15, color: .inkMuted)
                        Text(cat)
                            .buddyFont(11)
                            .foregroundStyle(Color.inkMuted)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(width: Self.width, alignment: .leading)
        }
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.sm))
        .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
        .accessibilityElement(children: .combine)
    }

    private var gradientFallback: some View {
        LinearGradient(
            colors: palettes[min(index, palettes.count - 1)].map { $0.opacity(0.82) },
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .overlay { Text(place.stickerEmoji).buddyFont(32) }
    }
}

// MARK: – GLASS CIRCLE BUTTON STYLE

struct GlassCircleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .glassCircle()
            .mapControlShadow()
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: – MAP ICON BUTTON

struct MapIconButton: View {
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .buddyFont(15, .semibold)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// "Ver todas" desde la pestaña Fotos — grid simple de TODAS las fotos ya
/// cargadas (no vuelve a pedirlas al server). Tocar una la abre en grande.
struct PlaceFullGallerySheet: View {
    let placeName: String
    let photos: [String]

    @Environment(\.dismiss) private var dismiss
    @State private var visorFoto: VisorFotoInicio? = nil
    @Namespace private var photoZoom
    @State private var zoomIndex = 0
    private let columns = [GridItem(.flexible(), spacing: 3), GridItem(.flexible(), spacing: 3), GridItem(.flexible(), spacing: 3)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 3) {
                    ForEach(Array(photos.enumerated()), id: \.offset) { i, url in
                        // La celda la define un cuadrado vacío y la foto va
                        // ENCIMA, recortada a él. Con la foto como celda,
                        // scaledToFill la dejaba medir lo que quisiera y cada
                        // una se desbordaba sobre sus vecinas.
                        Color.sandLight
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                CachedImage(urlString: url) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: {
                                    Color.sandLight
                                }
                            }
                            .clipped()
                            .contentShape(Rectangle())
                            .photoZoomSource(id: i, in: photoZoom)
                            .onTapGesture { presentPhotoViewer { zoomIndex = i; visorFoto = VisorFotoInicio(indice: i) } }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Foto \(i + 1) de \(photos.count)")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { presentPhotoViewer { zoomIndex = i; visorFoto = VisorFotoInicio(indice: i) } }
                    }
                }
            }
            .navigationTitle(placeName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    ToolbarBackButton { dismiss() }
                }
            }
        }
        .fullScreenCover(item: $visorFoto) { inicio in
            PlacePhotoViewer(photos: photos, inicial: inicio.indice,
                             onShowing: { zoomIndex = $0 },
                             sourceFrame: { PhotoFrames.shared.source(PhotoFrames.key($0, photoZoom)) })
        }
    }
}

/// Con qué foto se abre el visor.
struct VisorFotoInicio: Identifiable {
    let indice: Int
    var id: Int { indice }
}

/// Visor de fotos a pantalla completa. Mismo paginador VERTICAL que el feed
/// del Home: tres fotos, un gesto = una foto, y el ciclo es aritmético
/// (módulo), así que después de la última viene la primera, sin fin.
/// La foto se ve ENTERA (scaledToFit): acá se mira el lugar, no se decora.
struct PlacePhotoViewer: View {
    // Mismo comportamiento que el visor de trips (Keyla, 21 Nov 2026: "homogenized
    // behavior"): deslizar de lado cambia de foto (ya no hacia arriba/abajo),
    // toque izquierda/derecha, pellizcar o doble toque para el zoom, deslizar
    // hacia abajo cierra, miniaturas abajo y la X arriba.
    let photos: [String]
    let inicial: Int

    @Environment(\.dismiss) private var dismiss
    @State private var current: Int
    @State private var drag: CGSize = .zero
    @State private var fading = false
    @State private var zoomed = false
    /// true con transición nativa de zoom (iOS 18+): el sistema cierra hacia abajo.
    var systemDismiss = false
    /// Avisa qué foto se ve: al cerrar vuelve a SU miniatura.
    var onShowing: (Int) -> Void = { _ in }

    /// Datos de la foto que se ve, arriba (Keyla, 23 Nov 2026: en productos,
    /// nombre, precio y tamaño, como el autor y el lugar en una publicación).
    var caption: ((Int) -> (title: String, detail: String?)?)? = nil
    /// Arrastre propio, pero al cerrar vuelve con zoom a la miniatura.
    var zoomsBack = false
    /// Dónde está en pantalla la foto de origen de cada página (Keyla, 3 Dic 2026):
    /// el visor crece desde ella y, al cerrar, la foto vuela de vuelta a su lugar.
    var sourceFrame: ((Int) -> PhotoSource?)? = nil
    /// Botones fijos de la página de origen: se ven encima de la foto que vuela.
    var landingChrome: AnyView? = nil

    /// Estados del vuelo compartido (Keyla, 3 Dic 2026, "como Facebook"):
    /// opening → presented (⇄ arrastre) → closing. Sin toques fuera de presented.
    private enum Phase { case opening, presented, closing }
    @State private var phase: Phase
    /// La única copia que vuela: marco, radio y la imagen ya cargada.
    @State private var flightRect: CGRect = .zero
    @State private var flightRadius: CGFloat = 0
    @State private var flightImage: UIImage?
    @State private var flightSource: PhotoSource?

    init(photos: [String], inicial: Int, systemDismiss: Bool = false, zoomsBack: Bool = false, onShowing: @escaping (Int) -> Void = { _ in },
         caption: ((Int) -> (title: String, detail: String?)?)? = nil, sourceFrame: ((Int) -> PhotoSource?)? = nil, landingChrome: AnyView? = nil) {
        self.sourceFrame = sourceFrame
        self.landingChrome = landingChrome
        _phase = State(initialValue: sourceFrame == nil ? .presented : .opening)
        self.zoomsBack = zoomsBack
        self.photos = photos
        self.inicial = inicial
        self.systemDismiss = systemDismiss
        self.onShowing = onShowing
        self.caption = caption
        _current = State(initialValue: photos.indices.contains(inicial) ? inicial : 0)
    }

    private var flying: Bool { phase != .presented && flightImage != nil }
    @State private var backdropLevel: Double = 1
    private var backdrop: Double { fading ? 0 : backdropLevel * PhotoDismissPhysics.backdrop(forDrag: drag.height) }

    private func image(at n: Int) -> UIImage? {
        guard photos.indices.contains(n), let u = URL(string: photos[n]) else { return nil }
        return ImageCache.shared.get(u)
    }
    private func viewerRect(_ img: UIImage) -> CGRect { PhotoGeometry.viewerRect(img) }
    private func currentRect(_ img: UIImage) -> CGRect { PhotoGeometry.draggedRect(img, drag: drag, scale: shrink) }
    private var springOpen: Animation { PhotoFlight.open }
    private var springClose: Animation { PhotoFlight.close }

    @ViewBuilder private var flightLayer: some View {
        if flying, let img = flightImage { PhotoFlightLayer(image: img, rect: flightRect, radius: flightRadius) }
    }

    private func open() async {
        guard phase == .opening else { return }
        guard let src = sourceFrame?(current), let img = image(at: current) else {
            // Sin original en pantalla o sin imagen cargada: aparece con un fundido.
            backdropLevel = 0
            phase = .presented
            withAnimation(.easeOut(duration: 0.2)) { backdropLevel = 1 }
            return
        }
        flightSource = src
        flightImage = img
        flightRect = src.imageRect(aspect: img.size.width / max(img.size.height, 1))
        flightRadius = src.cornerRadius
        backdropLevel = 0
        src.store.hidden = src.key
        // Un cuadro encima del original antes de crecer: sin salto.
        try? await Task.sleep(for: .milliseconds(16))
        withAnimation(springOpen, completionCriteria: .logicallyComplete) {
            flightRect = viewerRect(img)
            flightRadius = 0
            backdropLevel = 1
        } completion: {
            phase = .presented
        }
    }
    private var shrink: CGFloat { PhotoDismissPhysics.scale(forDrag: drag.height) }
    private var chrome: Double { zoomed || fading || phase != .presented ? 0 : max(0, 1 - Double(max(drag.height, 0)) / 150) }

    private var overlayBars: some View {
        VStack(spacing: 0) {
            topBar
            Spacer()
            if photos.count > 1 { thumbStrip }
        }
        .opacity(chrome)
        .allowsHitTesting(!zoomed)
        .animation(.easeInOut(duration: 0.2), value: zoomed)
    }

    private func prefetchAround(_ n: Int) {
        let near = [n + 1, n - 1].filter { photos.indices.contains($0) }
        ImagePrefetcher.prefetch(near.map { photos[$0] })
    }

    var body: some View {
        ZStack {
            Color.black.opacity(backdrop).ignoresSafeArea()
            pager.offset(drag).scaleEffect(shrink)
                .opacity(phase == .presented || flightImage == nil ? 1 : 0)
            flightLayer
            // Los botones de la página aparecen mientras la foto aterriza (Keyla, 3 Dic 2026).
            if phase != .presented { PhotoLandingChrome(chrome: landingChrome, visibility: 1 - backdropLevel) }
            overlayBars
        }
        .allowsHitTesting(phase == .presented)
        .task { await open() }
        .onDisappear { flightSource?.store.hidden = nil }
        .statusBarHidden(phase != .closing)
        .presentationBackground(.clear)
        .simultaneousGesture(closeDrag)
        .onChange(of: current) { _, n in
            prefetchAround(n); onShowing(n)
            // Se oculta el original de la foto que se ve ahora (vuelve a SU lugar).
            if let store = flightSource?.store ?? sourceFrame?(n)?.store {
                store.hidden = sourceFrame?(n)?.key
            }
        }
        .accessibilityAction(named: "Siguiente foto") { step(1) }
        .accessibilityAction(named: "Foto anterior") { step(-1) }
    }

    private var pager: some View {
        TabView(selection: $current) {
            ForEach(Array(photos.enumerated()), id: \.offset) { i, url in
                ZoomablePhoto(urlString: url,
                              onZoomChange: { zoomed = $0 },
                              onTap: { x in step(x < 0.5 ? -1 : 1) })
                // Toda la pantalla, igual que el vuelo (PhotoGeometry.viewerRect): con el
                // área segura la foto quedaba 14 pt más abajo y saltaba al aterrizar (3 Dic 2026).
                .ignoresSafeArea()
                .tag(i)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea()
    }

    /// La foto sigue al dedo, se achica y el fondo se aclara; al soltar, cierra
    /// por distancia o por un deslizar rápido, o vuelve a su lugar (Keyla, 21 Nov 2026).
    private var closeDrag: some Gesture {
        DragGesture(minimumDistance: 15)
            .onChanged { v in
                guard !zoomed, !systemDismiss, v.translation.height > 0,
                      abs(v.translation.height) > abs(v.translation.width) || drag != .zero else { return }
                drag = v.translation
            }
            .onEnded { v in
                guard !zoomed, !systemDismiss, drag != .zero else { return }
                if PhotoDismissPhysics.shouldDismiss(dy: v.translation.height, predictedDy: v.predictedEndTranslation.height) {
                    closeSmoothly()
                } else {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { drag = .zero }
                }
            }
    }

    private func closeSmoothly() {
        // Con miniatura de origen: la transición de zoom lleva la foto desde
        // donde está el dedo hasta su miniatura, sin bajar primero (Keyla, 25 Nov 2026).
        // La foto vuela de vuelta a su miniatura, desde donde la dejó el dedo.
        guard phase == .presented else { return }
        if !zoomed, let src = sourceFrame?(current), let img = image(at: current) {
            phase = .closing
            flightSource = src
            src.store.hidden = src.key
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) {
                flightImage = img
                flightRect = currentRect(img)      // desde donde soltó el dedo
                flightRadius = 0
                backdropLevel = PhotoDismissPhysics.backdrop(forDrag: drag.height)
                drag = .zero
            }
            withAnimation(springClose, completionCriteria: .logicallyComplete) {
                flightRect = src.imageRect(aspect: img.size.width / max(img.size.height, 1))
                flightRadius = src.cornerRadius
                backdropLevel = 0
            } completion: {
                // Aterrizó justo encima: se muestra el original y se quita el visor en el mismo cuadro.
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) {
                    src.store.hidden = nil
                    dismiss()
                }
            }
            return
        }
        flightSource?.store.hidden = nil
        if systemDismiss || zoomsBack { dismiss(); return }
        withAnimation(.easeOut(duration: 0.22)) { drag.height += 260; fading = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { dismiss() }
        }
    }

    private func step(_ d: Int) {
        let n = current + d
        guard photos.indices.contains(n) else { if d > 0 { closeSmoothly() }; return }
        Haptic.light()
        withAnimation(.easeInOut(duration: 0.25)) { current = n }
    }

    private var topBar: some View {
        HStack(alignment: .top) {
            if let info = caption?(current) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(info.title)
                        .buddyFont(16, .bold)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    let count = photos.count > 1 ? "\(current + 1) de \(photos.count)" : nil
                    let line = [info.detail, count].compactMap { $0 }.joined(separator: " · ")
                    if !line.isEmpty {
                        Text(line)
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
            } else if photos.count > 1 {
                Text("\(current + 1) de \(photos.count)")
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
            }
            Spacer()
            Button { closeSmoothly() } label: {
                Image(systemName: "xmark")
                    .buddyFont(15, .bold).foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.white.opacity(0.18), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cerrar")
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
                    ForEach(Array(photos.enumerated()), id: \.offset) { i, url in
                        CachedImage(urlString: url) { img in
                            img.resizable().scaledToFill()
                        } placeholder: { Color.white.opacity(0.1) }
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(i == current ? Color.white : .clear, lineWidth: 2))
                        .opacity(i == current ? 1 : 0.55)
                        .id(i)
                        .onTapGesture { Haptic.light(); withAnimation { current = i } }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Foto \(i + 1) de \(photos.count)")
                        .accessibilityAddTraits(i == current ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { withAnimation { current = i } }
                    }
                }
                .padding(.horizontal, Spacing.edge)
                .padding(.vertical, 12)
            }
            .onChange(of: current) { _, n in withAnimation { proxy.scrollTo(n, anchor: .center) } }
        }
        .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea())
    }
}

/// Rectángulo lat/lng para el mapa estilo Airbnb.
struct SpotBounds {
    let minLat: Double, minLng: Double, maxLat: Double, maxLng: Double
    var truncated = false

    init(minLat: Double, minLng: Double, maxLat: Double, maxLng: Double, truncated: Bool = false) {
        self.minLat = minLat; self.minLng = minLng
        self.maxLat = maxLat; self.maxLng = maxLng
        self.truncated = truncated
    }

    /// La región visible, agrandada `scale` veces alrededor de su centro.
    init(region: MKCoordinateRegion, scale: Double) {
        let halfLat = region.span.latitudeDelta  * scale / 2
        let halfLng = region.span.longitudeDelta * scale / 2
        self.init(minLat: region.center.latitude  - halfLat, minLng: region.center.longitude - halfLng,
                  maxLat: region.center.latitude  + halfLat, maxLng: region.center.longitude + halfLng)
    }

    func contains(_ o: SpotBounds) -> Bool {
        o.minLat >= minLat && o.maxLat <= maxLat && o.minLng >= minLng && o.maxLng <= maxLng
    }
}


// MARK: – Preguntar al negocio (chat viajero ↔ negocio, Keyla 20 Nov 2026)

/// Qué abrir: el viajero llega desde un lugar (spotId) con una tarjeta; el
/// negocio llega desde su bandeja con el id de la conversación.
struct BusinessChatTarget: Identifiable, Hashable {
    var id: String { conversationId ?? spotId ?? UUID().uuidString }
    var spotId: String? = nil
    var conversationId: String? = nil
    var title: String
    var card: BizCard? = nil
    /// Cabecera del chat (tablero «Conexiones · Chat», 1 Dic 2026).
    var photoUrl: String? = nil
    var category: String? = nil
    /// Texto para el cuadro de escribir (detalle de producto o pedir reserva, 2 Dic 2026).
    var draft: String? = nil
    /// true = el texto se envía solo al abrir (pedir reserva, hasta tener reservas).
    var autoSend = false
    /// true = se abre como el negocio (bandeja del negocio o aviso de una pregunta).
    var asBusiness = false
    /// «Pedir reserva»: viaja junto con el mensaje `draft`.
    var booking: BookingDraft? = nil
}

/// Última conversación vista, en memoria: al volver a abrir un chat se pinta al
/// instante y la red solo actualiza por detrás (Keyla, 4 Dic 2026: «parece que recarga»).
private extension View {
    /// Voltea en vertical: la lista del chat y cada fila (dos vueltas = derecho).
    func flippedForChat() -> some View { scaleEffect(x: 1, y: -1, anchor: .center) }

    /// Marca si la lista está en el final (con 40 pt de margen). iOS 17: se asume abajo.
    @ViewBuilder func tracksBottom(_ atBottom: Binding<Bool>) -> some View {
        if #available(iOS 18.0, *) {
            self.onScrollGeometryChange(for: Bool.self) { g in
                g.visibleRect.minY <= 40
            } action: { _, v in atBottom.wrappedValue = v }
        } else { self }
    }
}

/// Curva del teclado de iOS (UIView.AnimationCurve 7) como Bézier: el chat se mueve a la
/// par del teclado con la duración que trae la notificación.

@MainActor final class BizThreadCache {
    static let shared = BizThreadCache()
    private var byConversation: [String: BizThread] = [:]
    private var conversationBySpot: [String: String] = [:]
    func thread(conversationId: String?, spotId: String?, asBusiness: Bool = false) -> (String, BizThread)? {
        guard let id = conversationId ?? spotId.flatMap({ conversationBySpot[$0] }),
              // Una copia del otro lado mostraría los mensajes al revés.
              let t = byConversation[id], (t.side == "business") == asBusiness else { return nil }
        return (id, t)
    }
    func store(_ t: BizThread, conversationId: String, spotId: String?) {
        byConversation[conversationId] = t
        if let spotId { conversationBySpot[spotId] = conversationId }
    }
}

struct BusinessChatView: View {
    let target: BusinessChatTarget
    /// true = se empuja en la navegación de quien lo abre (desliza desde la derecha),
    /// sin ventana nueva encima (Keyla, 1 Dic 2026: «se siente como doble ventana»).
    var pushed: Bool = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var conversationId: String? = nil
    @State private var messages: [BizMessage] = []
    @State private var side = "traveler"
    @State private var pendingCard: BizCard? = nil
    /// Estado de las reservas de este chat y la que se está cambiando.
    @State private var bookings: [BizBooking] = []
    @State private var bookingWorking = false
    @State private var bookingSent = false
    @State private var proposing: BizBooking? = nil
    @State private var cancelling: BizBooking? = nil
    @State private var draftUsed = false
    @State private var text = ""
    @State private var sending = false
    @State private var errorText: String? = nil
    @State private var loading = true
    @State private var blocked = false
    @State private var blockedByMe = false
    @State private var confirmBlock = false
    @State private var noticeText: String? = nil
    /// Perfil del visitante (lado negocio) y foto de la tarjeta a pantalla completa (Keyla, 25 Nov 2026).
    @State private var travelerId: String? = nil
    @State private var showProfile = false
    @State private var cardPhoto: BizCard? = nil
    @Namespace private var cardZoom
    @FocusState private var focused: Bool
    @State private var keyboardInset: CGFloat = 0
    @State private var chatBottomY: CGFloat = 0

    /// Única fuente del teclado: lo que el teclado tapa del chat (pt). La lista y el campo
    /// se acomodan con este valor, en la misma animación (4 Dic 2026).
    /// El final de la lista está a la vista: solo entonces un mensaje nuevo baja la lista.
    @State private var atBottom = true
    @State private var otherReadAt: String? = nil
    @ObservedObject private var spotInfo = SpotInfoStore.shared
    @ObservedObject private var ownerPhotos = OwnerPhotoStore.shared
    /// «Ver» de la tarjeta fija: detalle del producto o, si no se puede, la página del negocio.
    @State private var productRoute: ProductDetailRoute? = nil
    @State private var businessCard: APIPlaceCard? = nil

    /// Foto del negocio: la que trae el destino o, desde la lista, la portada cargada aparte.
    private var businessPhoto: String? {
        side == "traveler" ? ownerPhotos.businessPhoto(spotId: target.spotId, given: target.photoUrl) : nil
    }

    var body: some View {
        if pushed {
            chatContent
                .tracksScreen(.chat)
                // Una sola flecha (la propia) y el campo de texto por encima de la
                // barra flotante; con el teclado abierto la barra se esconde.
                .navigationBarBackButtonHidden(true)
                // Sin barra de pestañas en el chat (como la Publicación, 1 Dic 2026).
                .hidesBuddyTabBar()
                // Deslizar desde el borde izquierdo vuelve atrás (la flecha propia quita el gesto nativo).
                .edgeSwipeBack { dismiss() }
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        } else {
            NavigationStack { chatContent }
                .tracksScreen(.chat)
                .edgeSwipeBack { dismiss() }
        }
    }

    @ViewBuilder private var chatContent: some View {
            VStack(spacing: 0) {
                chatHeader
                // Sin tarjeta fija arriba: cada mensaje muestra la suya (Keyla, 4 Dic 2026).
                if false, let pinned = pinnedCard {
                    pinnedView(pinned).padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
                }
                ScrollViewReader { proxy in
                    // Lista invertida (como las apps de chat): su borde fijo es el mensaje más
                    // nuevo. Cuando el teclado achica la lista, el último mensaje queda en su
                    // lugar sin ningún desplazamiento extra (4 Dic 2026).
                    ScrollView {
                        // VStack (no Lazy): alturas reales, la lista no pierde su lugar.
                        VStack(alignment: .leading, spacing: 4) {
                            // Ancla del final (arriba en la lista invertida).
                            Color.clear.frame(height: 1).id("chat-bottom")
                            ForEach(Array(messages.enumerated()).reversed(), id: \.element.id) { i, m in
                                // Una fila puede tener varias vistas (burbuja, hora, nota): se
                                // agrupan para voltearlas juntas y conservar su orden.
                                VStack(alignment: .leading, spacing: 4) { messageRow(i, m) }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(m.id).flippedForChat()
                            }
                            Group {
                                if loading {
                                    ProgressView().tint(Color.brand).frame(maxWidth: .infinity).padding(.top, 40)
                                } else if messages.isEmpty {
                                    Text(side == "traveler"
                                         ? "Escribe tu mensaje. El negocio te responderá aquí."
                                         : "Aún no hay mensajes.")
                                        .font(BT.footnote).foregroundStyle(Color.inkMuted)
                                        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                                        .padding(.top, 40).padding(.horizontal, Spacing.xl)
                                }
                            }
                            .flippedForChat()
                        }
                        .padding(.horizontal, 14).padding(.vertical, Spacing.md)
                    }
                    .flippedForChat()
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: messages.count) { old, new in
                        guard new > old, old > 0 else { return }
                        // Mensaje propio: siempre al final. Ajeno: solo si ya estaba abajo
                        // (no interrumpe a quien lee mensajes anteriores).
                        if messages.last?.senderRole == side || atBottom {
                            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("chat-bottom", anchor: .top) }
                        }
                    }
                    // ¿Está en el final? Se lee de la posición real de la lista.
                    .tracksBottom($atBottom)
                    // Teclado: un solo aviso (abrir, cerrar, cambiar de alto, cerrar
                    // arrastrando) y un solo valor. Sigue la curva y duración del teclado.
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
                        let end = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
                        let target = max(0, chatBottomY - end.minY)
                        guard abs(target - keyboardInset) > 0.5 else { return }
                        withAnimation(keyboardAnimation(n)) { keyboardInset = target }
                    }
                }
                VStack(spacing: 0) {
                    if side == "traveler", !blocked, text.isEmpty, !quickQuestions.isEmpty { quickRow }
                    composer
                }
                // Tocar Enviar o una pregunta rápida no cierra el teclado (Keyla, 4 Dic 2026).
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    KeyboardDismisser.keepOpenZones["business-chat"] = $0
                }
                .onDisappear { KeyboardDismisser.keepOpenZones["business-chat"] = nil }
            }
            // El teclado achica la lista y sube el campo juntos: no tapa los últimos mensajes
            // (antes solo subía el campo, encima de la lista; Keyla, 4 Dic 2026).
            .padding(.bottom, keyboardInset)
            .ignoresSafeArea(.keyboard)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { chatBottomY = $0 }
            .background(ConexionesStyle.fondo.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $productRoute) { r in ProductDetailView(route: r) }
            .navigationDestination(item: $proposing) { b in ProposeTimeView(booking: b) { replaceBooking($0) } }
            .alert("¿Cancelar la reserva?", isPresented: Binding(get: { cancelling != nil }, set: { if !$0 { cancelling = nil } }), presenting: cancelling) { b in
                Button("Volver", role: .cancel) {}
                Button("Cancelar reserva", role: .destructive) { Task { await changeBooking { try await APIClient.shared.cancelBooking(b) } } }
            } message: { b in
                Text("\(b.serviceName), \(BookingRules.whenInline(b.date, b.time)). Le avisamos al negocio en este chat.")
            }
            .navigationDestination(item: $businessCard) { c in PlaceDestination(card: c, source: .chat) }
            .navigationDestination(isPresented: $showProfile) {
                if let travelerId { TravelerProfileView(travelerId: travelerId, previewName: target.title) }
            }
            // El mismo visor de los productos: nombre, precio y tamaño arriba,
            // deslizar hacia abajo cierra (Keyla, 25 Nov 2026).
            .fullScreenCover(item: Binding(get: { cardPhoto.flatMap { c in c.imageUrl.map { PhotoURL(url: $0, card: c) } } },
                                           set: { if $0 == nil { cardPhoto = nil } })) { p in
                // Crece desde la miniatura de la tarjeta y vuelve a ella al cerrar.
                PlacePhotoViewer(photos: [p.url], inicial: 0, caption: { _ in
                    let detail = [p.card.price, p.card.subtitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    return (p.card.title, detail.isEmpty ? nil : detail)
                }, sourceFrame: { _ in PhotoFrames.shared.source(PhotoFrames.key(p.url, cardZoom)) })
            }
            .alert(side == "traveler" ? "¿Bloquear a este negocio?" : "¿Bloquear a esta persona?", isPresented: $confirmBlock) {
                Button("Cancelar", role: .cancel) {}
                Button("Bloquear", role: .destructive) { Task { await block() } }
            } message: {
                Text("Ya no podrán escribirse en esta conversación y desaparecerá de tu lista.")
            }
        .task { await open() }
        .task(id: "\(conversationId ?? "")|\(scenePhase == .active)") {
            // Mientras la pantalla está abierta Y la app al frente se revisan respuestas
            // nuevas; en segundo plano se detiene (auditoría, 29 Nov 2026).
            guard scenePhase == .active else { return }
            while !Task.isCancelled, conversationId != nil {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                await reload()
            }
        }
    }

    // MARK: Cabecera, tarjeta fija y preguntas rápidas (tablero «Conexiones · Chat»)

    private var subtitleLine: String {
        if side == "business" { return "Visitante" }
        let reply = target.spotId.flatMap { spotInfo.info[$0]?.attendant?.replyTime }
            .map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
            .map { $0.lowercased().hasPrefix("suele") ? $0 : "Suele responder en \($0)" }
        return [target.category, reply].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var chatHeader: some View {
        HStack(spacing: 10) {
            Button { Haptic.light(); dismiss() } label: {
                Image(systemName: "chevron.left").buddyFont(18, .semibold).foregroundStyle(Color.verde900)
                    .frame(width: 44, height: 44).background(Color.white, in: Circle()).backHitArea()
            }
            .accessibilityLabel("Volver a conexiones")
            Button { if side == "business", travelerId != nil { showProfile = true } } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(Color.paleSage)
                        if let url = businessPhoto {
                            CachedImage(urlString: url) { img in img.resizable().scaledToFill() } placeholder: { Color.paleSage }
                                .clipShape(Circle())
                        } else {
                            Text(String(target.title.prefix(1))).buddyFont(16, .bold).foregroundStyle(Color.verde900)
                        }
                    }
                    .frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(readableBusinessName(target.title)).buddyFont(16, .bold).foregroundStyle(Color.verde900).lineLimit(1)
                        if !subtitleLine.isEmpty {
                            Text(subtitleLine).buddyFont(12).foregroundStyle(Color.inkMuted).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(side == "business" ? "Ver perfil" : "")
            // Reportar y bloquear (App Store 1.2, contenido de usuarios).
            Menu {
                Menu("Reportar") {
                    ForEach(APIClient.bizReportReasons, id: \.code) { r in
                        Button(r.label) { Task { await report(r.code) } }
                    }
                }
                if !blocked {
                    Button(role: .destructive) { confirmBlock = true } label: { Label("Bloquear", systemImage: "hand.raised") }
                }
            } label: {
                Image(systemName: "ellipsis").buddyFont(18, .semibold).foregroundStyle(Color.verde900)
                    .frame(width: 44, height: 44).background(Color.white, in: Circle())
            }
            .disabled(conversationId == nil)
            .accessibilityLabel("Más opciones")
        }
        .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 12)
        .background(ConexionesStyle.fondo)
        .overlay(alignment: .bottom) { Rectangle().fill(Color(red: 0xE4/255, green: 0xE2/255, blue: 0xDA/255)).frame(height: 1) }
        .task {
            guard let id = target.spotId else { return }
            if target.photoUrl == nil { await ownerPhotos.loadIfNeeded(id) }
            await spotInfo.load(id)
        }
    }

    /// La última tarjeta de la conversación queda fija arriba: de qué se habla.
    private var pinnedCard: BizCard? {
        guard let m = messages.last(where: { $0.card != nil }) else { return nil }
        // Si lo último es una solicitud de reserva, su tarjeta ya lo dice todo: nada fijo arriba.
        if hasReserva { return nil }
        return m.card
    }
    private var hasReserva: Bool { messages.contains { ReservaRequest(body: $0.body) != nil } }

    private func pinnedView(_ c: BizCard) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Color.paleSage
                if let url = c.imageUrl {
                    CachedImage(urlString: url) { img in img.resizable().scaledToFill() } placeholder: { Color.paleSage }
                } else {
                    Image(systemName: c.kind == "product" ? "bag" : "storefront").foregroundStyle(Color.verde900)
                }
            }
            .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 12))
            .photoZoomSource(id: c.imageUrl ?? "", in: cardZoom, cornerRadius: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.kind == "product" ? "PREGUNTAS SOBRE" : "CONSULTA SOBRE").buddyFont(10, .bold).tracking(1)
                    .foregroundStyle(Color.terracota600)
                Text(c.title).buddyFont(15, .bold).foregroundStyle(Color.verde900).lineLimit(1)
                let detail = [c.price, c.subtitle].compactMap { $0 }.filter { !$0.isEmpty }
                if !detail.isEmpty {
                    (Text(c.price ?? "").bold().foregroundColor(Color.verde900)
                     + Text((c.price != nil && c.subtitle != nil ? " · " : "") + (c.subtitle ?? "")).foregroundColor(Color.inkMuted))
                        .buddyFont(13).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if c.kind == "product", (c.spotId ?? target.spotId) != nil {
                Button { Task { await openCardDetail(c) } } label: {
                    Text("Ver").buddyFont(13, .semibold).foregroundStyle(Color.verde900)
                        .padding(.horizontal, 12).frame(height: 32).background(ConexionesStyle.fondo, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ver \(c.title)")
            } else if c.imageUrl != nil {
                Text("Ver").buddyFont(13, .semibold).foregroundStyle(Color.verde900)
                    .padding(.horizontal, 12).frame(height: 32).background(ConexionesStyle.fondo, in: Capsule())
            }
        }
        .padding(.leading, 10).padding(.trailing, 12).padding(.vertical, 10)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.06), radius: 5, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: 18))
        .onTapGesture { if c.imageUrl != nil { presentPhotoViewer { cardPhoto = c } } }
        .accessibilityAddTraits(c.imageUrl == nil ? [] : .isButton)
    }

    /// Abre el detalle del producto de la tarjeta; si no se encuentra, la página del negocio.
    private func openCardDetail(_ c: BizCard) async {
        guard let spot = (c.spotId ?? target.spotId)?.lowercased() else { return }
        let card = SpotsStore.shared.spots.first { $0.id.lowercased() == spot }
            ?? SavedStore.shared.places.first { $0.id.lowercased() == spot }
            ?? SavedProductDetailLoader.minimalCard(id: spot, name: target.title)
        guard let card else { return }
        if let pid = c.productId {
            var offset = 0
            for _ in 0..<5 {
                guard let page = try? await APIClient.shared.fetchSpotProducts(spotId: spot, offset: offset) else { break }
                if let p = page.items.first(where: { $0.id == pid }) {
                    productRoute = ProductDetailRoute(card: card, product: p, presId: nil); return
                }
                if page.hasMore != true || page.items.isEmpty { break }
                offset += page.items.count
            }
        }
        businessCard = card
    }

    /// Preguntas rápidas según la categoría del negocio (Keyla, 1 Dic 2026).
    private var quickQuestions: [String] {
        let cat = (target.category ?? "").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        var out: [String] = []
        if cat.contains("transporte") { out.append(hasReserva ? "¿Me esperan si me demoro?" : "¿Hay salida hoy?") }
        else if HomeRowsView.isServiceCategory(target.category ?? "") { out.append("¿Tienen disponibilidad?") }
        else { out.append("¿Está abierto ahora?") }
        if !hasReserva { out.append("¿Dónde los encuentro?") }
        let pays = target.spotId.flatMap { spotInfo.info[$0]?.paymentMethods } ?? []
        if pays.contains(where: { $0.lowercased().contains("yape") }) { out.append("¿Aceptan Yape?") }
        else { out.append("¿Cómo puedo pagar?") }
        return out
    }

    private var quickRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(quickQuestions, id: \.self) { q in
                    Button { Haptic.select(); text = q; focused = true } label: {
                        Text(q).buddyFont(13, .semibold).foregroundStyle(Color.verde900)
                            .padding(.horizontal, 14).frame(height: 36)
                            .background(Color.white, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.bordeChip, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.vertical, 8)
    }

    // MARK: Mensajes agrupados (hora y día como el diseño)

    private func day(_ m: BizMessage) -> Date? { ConexionesStyle.parse(m.createdAt).map { Calendar.current.startOfDay(for: $0) } }

    private func dayLabel(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Hoy" }
        if cal.isDateInYesterday(d) { return "Ayer" }
        return BuddyFormat.dayDeMonth.string(from: d)
    }

    private func time(_ m: BizMessage) -> String {
        guard let d = ConexionesStyle.parse(m.createdAt) else { return "" }
        return BuddyFormat.hourMinute.string(from: d)
    }

    @ViewBuilder
    private func messageRow(_ i: Int, _ m: BizMessage) -> some View {
        let prev = i > 0 ? messages[i - 1] : nil
        let next = i + 1 < messages.count ? messages[i + 1] : nil
        let newDay = prev == nil || day(prev!) != day(m)
        let firstOfGroup = newDay || prev?.senderRole != m.senderRole
        let lastOfGroup = next == nil || next?.senderRole != m.senderRole || day(next!) != day(m)
        let mine = m.senderRole == side
        if newDay, let d = day(m) {
            Text(dayLabel(d)).buddyFont(12, .semibold).foregroundStyle(Color.inkMuted)
                .padding(.horizontal, 10).frame(height: 24)
                .background(Color.pista, in: Capsule())
                .frame(maxWidth: .infinity).padding(.top, i == 0 ? 0 : 8).padding(.bottom, 8)
        }
        if let r = ReservaRequest(body: m.body) {
            // Si la tarjeta del servicio ya estaba en el chat, el mensaje va sin ella: se usa la última foto conocida.
            let booking = bookings.first { $0.messageId == m.id }
            let past = booking == nil && r.isPast(sentAt: m.createdAt.flatMap { BuddyFormat.parseISO($0) })
            reservaCard(r, booking: booking, past: past, image: m.card?.imageUrl ?? target.card?.imageUrl
                        ?? messages.last(where: { $0.card?.imageUrl != nil })?.card?.imageUrl ?? businessPhoto)
                .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
            HStack(spacing: 4) {
                Text(time(m) + (mine ? " · Enviado" : ""))
                if mine, ConexionesStyle.isRead(lastAt: m.createdAt, readAt: otherReadAt) { ConexionesStyle.readCheck(size: 15) }
            }
            .buddyFont(11).foregroundStyle(Color.inkMuted)
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
            .padding(.horizontal, 4).padding(.top, 2).padding(.bottom, 6)
            if mine, side == "traveler", m.id == messages.last(where: { ReservaRequest(body: $0.body) != nil })?.id,
               booking.map({ $0.status == "pending" }) ?? !past {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle").font(.system(size: 16)).foregroundStyle(Color.verde900)
                    Text("\(readableBusinessName(target.title)) te responde en este chat: confirma la reserva o propone otro horario.")
                        .buddyFont(13).foregroundStyle(Color.verde900).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(hex: "E3ECE4"), in: RoundedRectangle(cornerRadius: 16))
                .padding(.bottom, 10)
            }
        } else {
        // Cada mensaje con su tarjeta de producto, encima del mensaje (Keyla, 4 Dic 2026).
        if let card = m.card {
            cardView(card).frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        }
        HStack(alignment: .bottom, spacing: 8) {
            if !mine {
                ZStack {
                    if lastOfGroup {
                        Circle().fill(Color.paleSage)
                        if let url = businessPhoto {
                            CachedImage(urlString: url) { img in img.resizable().scaledToFill() } placeholder: { Color.paleSage }.clipShape(Circle())
                        } else {
                            Text(String(target.title.prefix(1))).buddyFont(11, .bold).foregroundStyle(Color.verde900)
                        }
                    }
                }
                .frame(width: 26, height: 26)
            }
            Text(m.body)
                .buddyFont(15)
                .foregroundStyle(mine ? Color.white : Color.verde900)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(mine ? Color.verde900 : Color.white,
                            in: UnevenRoundedRectangle(topLeadingRadius: !mine && !firstOfGroup ? 6 : 20,
                                                       bottomLeadingRadius: !mine && lastOfGroup ? 6 : (!mine ? 6 : 20),
                                                       bottomTrailingRadius: mine && lastOfGroup ? 6 : (mine ? 6 : 20),
                                                       topTrailingRadius: mine && !firstOfGroup ? 6 : 20))
                .frame(maxWidth: UIScreen.main.bounds.width * 0.75, alignment: mine ? .trailing : .leading)
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        if lastOfGroup {
            HStack(spacing: 4) {
                Text(time(m))
                if mine, ConexionesStyle.isRead(lastAt: m.createdAt, readAt: otherReadAt) { ConexionesStyle.readCheck(size: 15) }
            }
            .buddyFont(11).foregroundStyle(Color.inkMuted)
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
            .padding(mine ? .trailing : .leading, mine ? 4 : 34)
            .padding(.top, 2).padding(.bottom, 10)
        }
        }
    }

    /// Tarjeta «RESERVA» (sin la etiqueta «Esperando respuesta»: Keyla, 4 Dic 2026) (tablero «Transporte · 2. Solicitud enviada»).
    /// Desde el 17 Dic 2026 el estado es real (sale del servidor) y la tarjeta trae sus botones.
    private func reservaCard(_ r: ReservaRequest, booking: BizBooking?, past: Bool, image: String?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            reservaInfo(r, booking: booking, past: past, image: image).accessibilityElement(children: .combine)
            if let booking { reservaActions(booking) }
        }
        .padding(14)
        .frame(maxWidth: 310)
        .background(Color.white, in: UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: 22,
                                                            bottomTrailingRadius: 6, topTrailingRadius: 22))
        .shadow(color: .black.opacity(0.06), radius: 5, y: 2)
    }

    /// Lo que cada lado puede hacer ahora; vencida o cancelada no tiene botones.
    @ViewBuilder private func reservaActions(_ b: BizBooking) -> some View {
        if side == "business" {
            if b.status == "pending" {
                BookingButtons(secondary: "Otro horario", primary: "Aceptar", working: bookingWorking,
                               onSecondary: { var p = b; p.travelerName = target.title; proposing = p },
                               onPrimary: { Task { await changeBooking { try await APIClient.shared.acceptBooking(b, asBusiness: true) } } })
                    .disabled(bookingWorking)
            } else if b.status == "proposed", let d = b.proposedDate, let t = b.proposedTime {
                Text("Propusiste \(BookingRules.whenInline(d, t)).").buddyFont(13, .semibold).foregroundStyle(Color(hex: "8A3F14"))
            }
        } else if b.status == "proposed", let d = b.proposedDate, let t = b.proposedTime {
            Text("\(readableBusinessName(target.title)) propone \(BookingRules.whenInline(d, t))\(b.proposedReturnTime.map { ", regreso \(BookingRules.shortTime($0))" } ?? "").")
                .buddyFont(14, .semibold).foregroundStyle(Color(hex: "8A3F14")).fixedSize(horizontal: false, vertical: true)
            BookingButtons(secondary: "Cancelar", primary: "Aceptar horario", working: bookingWorking,
                           onSecondary: { cancelling = b },
                           onPrimary: { Task { await changeBooking { try await APIClient.shared.acceptBooking(b, asBusiness: false) } } })
                .disabled(bookingWorking)
        } else if b.status == "pending" || b.status == "confirmed" && b.date >= BookingRules.today() {
            Button { cancelling = b } label: {
                Text(b.status == "pending" ? "Cancelar solicitud" : "Cancelar reserva").buddyFont(14, .bold)
                    .foregroundStyle(Color.errorRed).frame(maxWidth: .infinity).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(bookingWorking)
        }
    }

    private func replaceBooking(_ b: BizBooking) {
        if let i = bookings.firstIndex(where: { $0.id == b.id }) { bookings[i] = b }
    }

    private func changeBooking(_ action: () async throws -> BizBooking) async {
        bookingWorking = true; errorText = nil
        defer { bookingWorking = false }
        do { replaceBooking(try await action()); Haptic.success() } catch { errorText = bookingErrorText(error) }
        await reload()
    }

    /// Los datos del mensaje; si se aceptó otro horario, la fecha y la hora nuevas.
    private func reservaFields(_ r: ReservaRequest, _ b: BizBooking?) -> [(label: String, value: String)] {
        guard let b else { return r.fields }
        return r.fields.map { f in
            switch f.label {
            case "Fecha": return (f.label, BookingRules.dayText(b.date))
            case "Hora", "Recojo": return (f.label, BookingRules.shortTime(b.time))
            case "Regreso": return (f.label, b.returnTime.map(BookingRules.shortTime) ?? f.value)
            default: return f
            }
        }
    }

    private func reservaInfo(_ r: ReservaRequest, booking: BizBooking?, past: Bool, image: String?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("RESERVA").buddyFont(10, .bold).tracking(1).foregroundStyle(Color.terracota600)
                Spacer()
                if let booking {
                    let ok = booking.status == "confirmed"
                    let waiting = booking.status == "pending" || booking.status == "proposed"
                    Text(booking.statusText(asBusiness: side == "business")).buddyFont(11, .bold)
                        .foregroundStyle(ok ? Color.success : waiting ? Color(hex: "8A3F14") : Color.inkMuted)
                        .padding(.horizontal, 10).frame(minHeight: 24)
                        .background(ok ? Color.paleSage : waiting ? Color(hex: "FBE7DA") : Color.pista, in: Capsule())
                } else if past {
                    Text("Vencida").buddyFont(11, .bold).foregroundStyle(Color.inkMuted)
                        .padding(.horizontal, 10).frame(minHeight: 24).background(Color.pista, in: Capsule())
                }
            }
            HStack(spacing: 10) {
                Color.paleSage.frame(width: 48, height: 48)
                    .overlay(CachedImage(urlString: image) { img in img.resizable().scaledToFill() } placeholder: { Color.paleSage })
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.title).buddyFont(14, .heavy).foregroundStyle(Color.verde900).lineLimit(2)
                    if let route = r.route { Text(route).buddyFont(12).foregroundStyle(Color.inkMuted).lineLimit(2) }
                }
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(reservaFields(r, booking), id: \.label) { f in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.label).buddyFont(11).foregroundStyle(Color.inkMuted)
                        Text(f.value).buddyFont(14, .heavy).foregroundStyle(Color.verde900).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(ConexionesStyle.fondo, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            if let note = r.note {
                Text("Nota: \(note)").buddyFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            if let total = r.total {
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    Text(side == "business" ? "\(target.title) te paga" : "Total a pagar a \(readableBusinessName(target.title))").buddyFont(13).foregroundStyle(Color.inkMuted)
                    Spacer()
                    Text(total).buddyFont(17, .heavy).foregroundStyle(Color.verde900)
                }
            }
        }
    }

    // MARK: Burbujas

    @ViewBuilder
    private func bubble(_ m: BizMessage) -> some View {
        let mine = m.senderRole == side
        VStack(alignment: mine ? .trailing : .leading, spacing: 6) {
            if let card = m.card { cardView(card) }
            Text(m.body)
                .buddyFont(16)
                .foregroundStyle(mine ? Color.inkInverse : Color.ink)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(mine ? Color.brand : Color.surface, in: RoundedRectangle(cornerRadius: 18))
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .padding(mine ? .leading : .trailing, 48)
    }

    private func cardView(_ c: BizCard) -> some View {
        HStack(spacing: 10) {
            AsyncImage(url: c.imageUrl.flatMap(URL.init(string:))) { img in img.resizable().scaledToFill() } placeholder: {
                Image(systemName: c.kind == "product" ? "bag" : "storefront").foregroundStyle(Color.brand)
            }
            .frame(width: 48, height: 48)
            .background(Color.paleSage)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .photoZoomSource(id: c.imageUrl ?? "", in: cardZoom, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.kind == "product" ? (target.draft == nil ? "Pregunta sobre este producto" : (target.autoSend ? "Tu solicitud" : "Tu pedido")) : "Consulta sobre este lugar")
                    .font(BT.caption1).foregroundStyle(Color.inkMuted)
                Text(c.title).font(BT.footnoteBold).foregroundStyle(Color.ink).lineLimit(2)
                if let line = [c.subtitle, c.price].compactMap({ $0 }).joined(separator: " · ").nilIfEmpty {
                    Text(line).font(BT.caption1).foregroundStyle(Color.brand)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: 280, alignment: .leading)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.hairline, lineWidth: 1))
        // Toda la tarjeta abre la foto a pantalla completa (Keyla, 25 Nov 2026).
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture { if c.imageUrl != nil { presentPhotoViewer { cardPhoto = c } } }
        .accessibilityAddTraits(c.imageUrl == nil ? [] : .isButton)
    }

    // MARK: Escribir

    @ViewBuilder
    private var composer: some View {
        if blocked {
            VStack(spacing: 6) {
                if let noticeText { Text(noticeText).font(BT.caption1).foregroundStyle(Color.brand) }
                Text(blockedByMe ? "Bloqueaste esta conversación." : "Esta conversación ya no recibe mensajes.")
                    .font(BT.footnote).foregroundStyle(Color.inkMuted)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Spacing.edge).padding(.vertical, 16)
            .background(Color.canvas)
        } else {
            writer
        }
    }

    private var writer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let pendingCard {
                HStack(spacing: 8) {
                    cardView(pendingCard)
                    Button { self.pendingCard = nil } label: {
                        Image(systemName: "xmark").buddyFont(12, .bold).foregroundStyle(Color.inkMuted)
                            .frame(width: 32, height: 32).background(Color.sageTint, in: Circle())
                    }
                    .accessibilityLabel("Quitar tarjeta")
                }
            }
            if let noticeText { Text(noticeText).font(BT.caption1).foregroundStyle(Color.brand) }
            if let errorText { Text(errorText).font(BT.caption1).foregroundStyle(Color.errorRed) }
            HStack(spacing: 8) {
                TextField(side == "traveler" ? "Escribe tu mensaje…" : "Escribe tu respuesta…", text: $text, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($focused)
                    .buddyFont(15)
                    .padding(.horizontal, 16).padding(.vertical, 13)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 24))
                Button { Task { await send() } } label: {
                    Group {
                        if sending { ProgressView().tint(Color.inkInverse) }
                        else { Image(systemName: "arrow.up").buddyFont(16, .bold) }
                    }
                    .foregroundStyle(Color.inkInverse)
                    .frame(width: 48, height: 48)
                    .background(canSend ? Color.verde900 : Color.inkMuted.opacity(0.4), in: Circle())
                }
                .disabled(!canSend)
                .accessibilityLabel("Enviar")
            }
        }
        .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 10)
        .background(ConexionesStyle.fondo)
    }

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !sending && conversationId != nil
    }

    // MARK: Datos

    private func open() async {
        pendingCard = target.card
        if let (id, t) = BizThreadCache.shared.thread(conversationId: target.conversationId, spotId: target.spotId, asBusiness: target.asBusiness) {
            conversationId = id
            apply(t)
            loading = false
        }
        do {
            if let id = target.conversationId {
                conversationId = id
            } else if let spotId = target.spotId {
                conversationId = try await APIClient.shared.startBusinessChat(spotId: spotId).id
            }
            await reload()
            // Si ya se mandó una tarjeta igual, no se repite.
            if let c = pendingCard, messages.contains(where: { $0.card == c }) { pendingCard = nil }
            if let d = target.draft, !draftUsed {
                draftUsed = true
                text = d
                if target.autoSend { await send() }
            }
            // El teclado se abre solo cuando la persona toca el campo (Keyla, 4 Dic 2026).
        } catch {
            errorText = message(for: error)
        }
        loading = false
    }

    private func reload() async {
        guard let id = conversationId,
              let thread = try? await APIClient.shared.businessChatMessages(conversationId: id, asBusiness: target.asBusiness) else { return }
        BizThreadCache.shared.store(thread, conversationId: id, spotId: target.spotId)
        apply(thread)
        BizPending.shared.markOpened(id)
    }

    /// Solo cambia lo que cambió: con los mismos mensajes la lista no se vuelve a dibujar.
    private func apply(_ thread: BizThread) {
        if side != thread.side { side = thread.side }
        if let t = thread.conversation?.travelerId, travelerId != t { travelerId = t }
        if blocked != (thread.blocked ?? false) { blocked = thread.blocked ?? false }
        if blockedByMe != (thread.blockedByMe ?? false) { blockedByMe = thread.blockedByMe ?? false }
        if otherReadAt != thread.otherReadAt { otherReadAt = thread.otherReadAt }
        if let b = thread.bookings, b != bookings { bookings = b }
        if thread.messages != messages { messages = thread.messages }
    }

    private func report(_ reason: String) async {
        guard let id = conversationId else { return }
        errorText = nil
        do {
            try await APIClient.shared.reportBusinessChat(conversationId: id, reason: reason, asBusiness: target.asBusiness)
            noticeText = "Gracias. Revisaremos este reporte."
            Haptic.success()
        } catch {
            errorText = "No pudimos enviar el reporte. Intenta de nuevo."
        }
    }

    private func block() async {
        guard let id = conversationId else { return }
        errorText = nil
        do {
            try await APIClient.shared.blockBusinessChat(conversationId: id, asBusiness: target.asBusiness)
            blocked = true; blockedByMe = true
            focused = false
            Haptic.success()
        } catch {
            errorText = "No pudimos bloquear. Intenta de nuevo."
        }
    }

    private func send() async {
        guard let id = conversationId else { return }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // La reserva va solo con su propio mensaje: si la persona lo cambió, es un mensaje normal.
        let booking = !bookingSent && body == target.draft?.trimmingCharacters(in: .whitespacesAndNewlines) ? target.booking : nil
        sending = true
        errorText = nil
        defer { sending = false }
        do {
            let m = try await APIClient.shared.sendBusinessChat(conversationId: id, body: body, card: pendingCard, asBusiness: target.asBusiness, booking: booking)
            if booking != nil { bookingSent = true }
            if let b = m.booking { bookings.append(b) }
            if side != "business", !messages.contains(where: { $0.senderRole == m.senderRole }), let spot = target.spotId {
                Telemetry.track(.businessQuestionSent(businessId: spot.lowercased(), conversationId: id.lowercased(), pendingCard.map { $0.kind == "product" ? .product : .place } ?? .none))
            }
            messages.append(m)
            text = ""
            pendingCard = nil
            Haptic.success()
        } catch {
            errorText = message(for: error)
            // 409: ya estaba pedida. El texto no se queda en el campo para mandarlo sin reserva.
            if booking != nil, case APIError.server(409, _) = error { text = ""; pendingCard = nil; bookingSent = true }
        }
    }

    private func message(for error: Error) -> String {
        // Mensajes del servidor en español (p. ej. "Este es tu negocio"); los técnicos no se muestran.
        if case APIError.server(_, let msg) = error, !msg.isEmpty,
           !["Unknown error", "Route not found", "Not found", "Unauthorized", "Error interno"].contains(msg) { return msg }
        return "No pudimos enviar. Revisa tu conexión e intenta de nuevo."
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}


/// Mientras el visor de productos está abierto, la fila (o la cuadrícula) se
/// mueve sin animación hasta la tarjeta de la foto que se ve, para que al
/// cerrar la foto vuelva a su miniatura (Keyla, 23 Nov 2026).
struct FollowProductViewer: ViewModifier {
    let shownId: String?
    let active: Bool
    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.onChange(of: shownId) { _, id in
                guard active, let id else { return }
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }
}


/// Una presentación de un producto en la fila "Productos locales" de Inicio.
struct LocalProductTile: Identifiable {
    let id: String
    let card: APIPlaceCard
    let product: FincasProduct
    let pres: FincasProduct.Presentation?

    /// Una por presentación visible (un servicio, una sola vez); el producto solo, si no tiene ninguna.
    static func tiles(card: APIPlaceCard, items: [FincasProduct]) -> [LocalProductTile] {
        items.flatMap { p -> [LocalProductTile] in
            let shown = OfferUnits.listed(p.presentations ?? [])
            if shown.isEmpty { return [LocalProductTile(id: "\(card.id)-\(p.id)", card: card, product: p, pres: nil)] }
            return shown.map { LocalProductTile(id: "\(card.id)-\(p.id)-\($0.id)", card: card, product: p, pres: $0) }
        }
    }

    /// La lista de Buscar: primero los de Inicio, en su orden, y después todos los demás, sin repetir.
    static func searchList(first: [LocalProductTile], all: [LocalProductTile]) -> [LocalProductTile] {
        var seen = Set<String>()
        return (first + all).filter { seen.insert($0.id).inserted }
    }
}

/// Cara de la tarjeta de producto del panel (foto cuadrada, nombre, precio y
/// tamaño). Inicio la usa para que el producto se vea igual en los dos lugares.
struct ProductCardFace: View {
    let product: FincasProduct
    let pres: FincasProduct.Presentation?
    var side: CGFloat = 114

    private var cover: String? {
        guard let pr = pres else { return product.coverUrl }
        let own = pr.photos?.first?.url ?? pr.photoUrl
        return (own?.isEmpty == false ? own : nil) ?? product.coverUrl
    }

    var body: some View {
        ProductCardLayout(
            image: { CachedImage(urlString: cover) { img in img.resizable().scaledToFill() }
                placeholder: { Image(systemName: "bag").foregroundStyle(Color.brand) } },
            name: product.name,
            price: (pres?.price ?? (product.presentations ?? []).filter({ $0.visible != false }).compactMap(\.price).min()).map { PlaceGuideDetailSheet.soles($0) },
            label: pres?.label,
            side: side)
    }
}

/// El dibujo de la tarjeta de producto, compartido por Inicio, el panel y la
/// vista previa de "Nuevo producto" (Keyla, 26 Nov 2026).
struct ProductCardLayout<Img: View>: View {
    @ViewBuilder let image: () -> Img
    let name: String
    let price: String?
    let label: String?
    var side: CGFloat = 114
    /// Oculta el texto sin cambiar el alto (paso 1 de "Nuevo producto").
    var textHidden = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            image()
                .frame(width: side, height: side)
                .background(Color.paleSage)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Group {
                Text(name).font(BT.caption1).foregroundStyle(Color.ink).lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if let price { Text(price).font(BT.footnoteBold).foregroundStyle(Color.brand) }
                    if let label, !label.isEmpty { Text(label).font(BT.caption1).foregroundStyle(Color.inkMuted) }
                }
                .lineLimit(1).minimumScaleFactor(0.8)
            }
            .opacity(textHidden ? 0 : 1)
            .accessibilityHidden(textHidden)
        }
        .frame(width: side, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}


/// Producto elegido en la fila "Productos locales" de Inicio: el panel del lugar
/// lo muestra primero. Se consume una vez al abrir el panel.
enum ProductFocus {
    private static var pending: (spotId: String, entryId: String, at: Date)?
    static func set(spotId: String, productId: String, presentationId: String?) {
        pending = (spotId.lowercased(), presentationId.map { "\(productId)-\($0)" } ?? productId, Date())
    }
    /// Solo vale unos segundos: si el lugar se abre por otro camino más tarde, no aplica.
    static func take() -> String? {
        defer { pending = nil }
        guard let p = pending, Date().timeIntervalSince(p.at) < 10 else { return nil }
        return p.entryId
    }
}

private struct PhotoURL: Identifiable { let url: String; let card: BizCard; var id: String { url } }


// MARK: - Recomendar con fotos (sin editor)

private struct RecommendPhotosPlaceIdKey: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    /// Lugar abierto desde "Recomendar un lugar" (Keyla, 25 Nov 2026).
    var recommendPhotosPlaceId: String? {
        get { self[RecommendPhotosPlaceIdKey.self] }
        set { self[RecommendPhotosPlaceIdKey.self] = newValue }
    }
}

/// "Añadir foto" para quien recomienda: la tarjeta punteada del dueño
/// (DashedAddTile) que abre el selector de fotos. Al elegir, se crea la
/// recomendación (o se reusa la que ya tiene) y se suben las fotos en segundo
/// plano con el aviso de subida.
/// Subida de fotos de un viajero a un lugar: crea su recomendación y la publica.
/// La usan «Añadir foto» (Recomendar) y «¿Pasaste por aquí?» (Fotos).
enum TravelerPhotoUpload {
    static func upload(spotId: String, datas: [Data]) async -> Bool {
        let images: [UIImage] = datas.compactMap { UIImage(data: $0) }
        guard !images.isEmpty else { return false }
        do {
            let journey = try await APIClient.shared.createJourney(
                destinationId: nil, placeId: nil, spotId: spotId, lat: nil, lng: nil, attachToTrip: false)
            let pages = images.compactMap { MemoirPersistence.shared.photoPage($0, journeyId: journey.id) }
            var all = MemoirPersistence.shared.load(journeyId: journey.id)
            all.append(contentsOf: pages)
            MemoirPersistence.shared.save(all, journeyId: journey.id)
            try await APIClient.shared.publishJourney(journeyId: journey.id, tripId: journey.tripId, pages: pages)
            await MainActor.run { NotificationCenter.default.post(name: .journeyPublished, object: journey.id) }
            return true
        } catch {
            return false
        }
    }
}

/// «¿Pasaste por aquí?» al final de Fotos (rediseño, Keyla 1 Dic 2026).
struct TravelerPhotoUploadCard: View {
    let spotId: String
    let placeName: String
    var onUploaded: () async -> Void = {}
    @State private var showCapture = false
    @State private var working = false
    @State private var failed = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "camera")
                .buddyFont(20, .medium).foregroundStyle(Color.verde900)
                .frame(width: 48, height: 48).background(Color.white, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("¿Pasaste por aquí?").buddyFont(15, .semibold).foregroundStyle(Color.verde900)
                Text(failed ? "No se pudo subir. Revisa tu conexión e intenta de nuevo."
                            : "Comparte tu foto y ayuda a otros viajeros a conocer \(placeName).")
                    .buddyFont(13).foregroundStyle(failed ? Color.errorRed : Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button { showCapture = true } label: {
                Group {
                    if working { ProgressView().tint(.white) } else { Text("Subir") }
                }
                .buddyFont(14, .semibold).foregroundStyle(.white)
                .padding(.horizontal, 16).frame(height: 44)
                .background(Color.verde900, in: Capsule())
            }
            .buttonStyle(.pressable)
            .disabled(working)
            .accessibilityLabel("Subir foto")
        }
        .padding(16)
        .background(Color.salvia50, in: RoundedRectangle(cornerRadius: 20))
        .photoCapture(isPresented: $showCapture, maxCount: 10) { datas in
            guard !datas.isEmpty else { return }
            working = true; failed = false
            Task {
                let ok = await TravelerPhotoUpload.upload(spotId: spotId, datas: datas)
                if ok { Haptic.success(); await onUploaded() }
                await MainActor.run { working = false; failed = !ok }
            }
        }
    }
}

struct RecommendAddPhotoTile: View {
    let spotId: String
    var side: CGFloat = 115
    var height: CGFloat = 115
    @State private var showCapture = false
    @State private var working = false

    var body: some View {
        // Cámara al instante, con la galería en la misma pantalla (Keyla, 26 Nov 2026).
        Button { showCapture = true } label: {
            DashedAddTile(title: "Añadir foto", loading: working, side: side)
                .frame(width: side, height: height)
        }
        .buttonStyle(.plain)
        .disabled(working)
        .photoCapture(isPresented: $showCapture, maxCount: 10) { datas in
            guard !datas.isEmpty else { return }
            working = true
            Task {
                let ok = await TravelerPhotoUpload.upload(spotId: spotId, datas: datas)
                await MainActor.run { working = false; if ok { Haptic.success() } }
            }
        }
        .accessibilityLabel("Añadir foto")
    }
}


/// Descripción y horario públicos de un lugar con negocio (Mi negocio los publica).
/// Sin datos no muestra nada. Nunca muestra el WhatsApp (el servidor no lo envía).
struct PlacePublicInfo: View {
    let spotId: String
    var showsAbout: Bool = true
    var placeName: String = ""
    var onExpand: () -> Void = {}
    @ObservedObject private var store = SpotInfoStore.shared
    private var info: APIClient.SpotInfo? { store.info[spotId] }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if showsAbout, let about = info?.about, !about.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Sobre el lugar").buddyFont(17, .bold).foregroundStyle(Color.verde900)
                    Text(about).buddyFont(15).foregroundStyle(Color.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    // Etiquetas del negocio (migración 043).
                    if let tags = info?.tags, !tags.isEmpty {
                        FlowLayoutTags(tags: tags).padding(.top, 4)
                    }
                }
            } else if showsAbout, let tags = info?.tags, !tags.isEmpty {
                FlowLayoutTags(tags: tags)
            }
            // Horario de la semana siempre a la vista, con hoy resaltado (rediseño, 1 Dic 2026).
            if let hours = info?.hours, hours.count == 7 {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        BuddyIcon(name: .horario, size: 20, duotone: false)
                        Text("Horario").buddyFont(17, .bold).foregroundStyle(Color.verde900)
                        Spacer()
                        Text(Self.nowText(hours)).buddyFont(12, .semibold)
                            .foregroundStyle(Self.isOpenNow(hours) ? Color.success : Color.inkMuted)
                    }
                    VStack(spacing: 0) {
                        ForEach(hours.sorted { $0.day < $1.day }) { d in
                            let today = d.day == Self.today
                            HStack {
                                Text(DayHours.names[d.day] + (today ? " · hoy" : ""))
                                    .font(.system(size: 14, weight: today ? .semibold : .regular))
                                Spacer()
                                Text(d.open ? "\(HoursSummary.time(d.from)) – \(HoursSummary.time(d.to))" : "Cerrado")
                                    .font(.system(size: 14, weight: today ? .semibold : .regular))
                                    .foregroundStyle(d.open ? Color.verde900 : Color.inkMuted)
                            }
                            .foregroundStyle(Color.verde900)
                            .padding(.horizontal, 14).frame(height: 40)
                            .background(today ? Color.salvia100 : Color.clear)
                        }
                    }
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.border, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Horario. \(Self.nowText(hours)). \(HoursSummary.text(hours))")
                }
            }
            if showsAbout, let pays = info?.paymentMethods, !pays.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Formas de pago").buddyFont(17, .bold).foregroundStyle(Color.verde900)
                    FlowLayoutTags(tags: pays.map(PaymentMethod.label), style: .outline)
                }
                .accessibilityElement(children: .combine)
            }
            if showsAbout, let a = info?.attendant, a.name != nil || a.replyTime != nil {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Quién te atiende").buddyFont(17, .bold).foregroundStyle(Color.verde900)
                    HStack(spacing: 12) {
                        Text(Self.initials(a.name ?? placeName))
                            .buddyFont(16, .bold).foregroundStyle(Color.verde900)
                            .frame(width: 48, height: 48).background(Color.salvia100, in: Circle())
                        VStack(alignment: .leading, spacing: 3) {
                            Text(a.name ?? placeName).buddyFont(15, .semibold).foregroundStyle(Color.verde900)
                            if let note = a.note, !note.isEmpty {
                                Text(note).buddyFont(13).foregroundStyle(Color.inkMuted)
                            }
                            if let r = a.replyTime {
                                Text(r).buddyFont(13, .medium).foregroundStyle(Color.success)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.border, lineWidth: 1))
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .task(id: spotId) { await store.load(spotId) }
    }

    static func initials(_ name: String) -> String {
        name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
    }

    /// 0 = lunes … 6 = domingo, hora de Perú (el negocio está en Villa Rica).
    static var today: Int { (calendar.component(.weekday, from: Date()) + 5) % 7 }
    private static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Lima") ?? .current; return c
    }
    private static var nowMinutes: Int {
        let c = calendar.dateComponents([.hour, .minute], from: Date()); return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
    static func isOpenNow(_ hours: [DayHours]) -> Bool {
        guard let d = hours.first(where: { $0.day == today }), d.open else { return false }
        return nowMinutes >= d.from && nowMinutes < d.to
    }
    static func nowText(_ hours: [DayHours]) -> String {
        if let d = hours.first(where: { $0.day == today }), d.open {
            if nowMinutes < d.from { return "Cerrado ahora · abre \(HoursSummary.time(d.from))" }
            if nowMinutes < d.to { return "Abierto ahora · cierra \(HoursSummary.time(d.to))" }
        }
        for i in 1...7 {
            let day = (today + i) % 7
            if let d = hours.first(where: { $0.day == day }), d.open {
                return "Cerrado ahora · abre \(i == 1 ? "mañana" : DayHours.names[day].lowercased()) \(HoursSummary.time(d.from))"
            }
        }
        return "Cerrado"
    }
}


/// «● Abierto · Cierra a las 6:00 p. m.» bajo el nombre del negocio. Usa el horario
/// que el negocio publicó (la misma caché que la pestaña Información). Sin horario no muestra nada.
struct PlaceOpenStatus: View {
    let spotId: String
    @State private var hours: [DayHours]?

    var body: some View {
        // VStack y no Group: un Group vacío nunca corre su .task y el horario no llegaba.
        VStack(alignment: .leading, spacing: 0) {
            if let hours, hours.count == 7 {
                let open = PlacePublicInfo.isOpenNow(hours)
                HStack(spacing: 5) {
                    Circle().fill(open ? Color.success : Color.errorRed).frame(width: 7, height: 7)
                    // «Abierto» en verde y el resto en gris, como el diseño.
                    let parts = PlacePublicInfo.nowText(hours).components(separatedBy: " · ")
                    let head = (parts.first ?? "").replacingOccurrences(of: " ahora", with: "")
                    let tail = parts.dropFirst().joined(separator: " · ")
                        .replacingOccurrences(of: "cierra ", with: "Cierra a las ")
                        .replacingOccurrences(of: "abre ", with: "Abre ")
                    (Text(head).foregroundStyle(open ? Color.success : Color.inkMuted).fontWeight(.semibold)
                     + Text(tail.isEmpty ? "" : " · \(tail)").foregroundStyle(Color.inkMuted))
                        .buddyFont(13)
                        .lineLimit(1)
                }
                .padding(.top, 2)
            }
        }
        .task(id: spotId) {
            if let info = try? await APIClient.shared.fetchSpotInfo(spotId: spotId) { hours = info.hours }
        }
    }
}


// MARK: - Información del lugar: datos compartidos (Keyla, 1 Dic 2026)

/// Una sola lectura de /spots/:id/info para la ficha y el botón Guardar.
/// Lo ya visto aparece al instante; se refresca en silencio.
@MainActor final class SpotInfoStore: ObservableObject {
    static let shared = SpotInfoStore()
    @Published var info: [String: APIClient.SpotInfo] = [:]
    private var inFlight: Set<String> = []

    func load(_ spotId: String) async {
        guard inFlight.insert(spotId).inserted else { return }
        defer { inFlight.remove(spotId) }
        if let fresh = try? await APIClient.shared.fetchSpotInfo(spotId: spotId), fresh != info[spotId] {
            info[spotId] = fresh
        }
    }

    /// Cambia al instante y vuelve atrás si el servidor falla.
    func toggleSaved(_ spotId: String) async -> Bool {
        let was = info[spotId]?.savedByMe ?? false
        info[spotId]?.savedByMe = !was
        do {
            try await APIClient.shared.setSpotSaved(spotId: spotId, saved: !was)
            // Guardados se actualiza al guardar o quitar un lugar (Keyla, 3 Dic 2026).
            Task { @MainActor in await SavedStore.shared.load() }
            return true
        }
        catch { info[spotId]?.savedByMe = was; return false }
    }
}

enum PaymentMethod {
    static let all = ["efectivo", "yape", "plin", "tarjeta", "transferencia"]
    static func label(_ key: String) -> String {
        switch key {
        case "efectivo": return "Efectivo"
        case "yape": return "Yape"
        case "plin": return "Plin"
        case "tarjeta": return "Tarjeta"
        case "transferencia": return "Transferencia"
        default: return key.capitalized
        }
    }
}

/// Botón Guardar de la ficha, del mismo tamaño que Escribir y Compartir.
struct SaveSpotButton: View {
    let spotId: String
    @ObservedObject private var store = SpotInfoStore.shared
    @State private var failed = false
    private var saved: Bool { store.info[spotId]?.savedByMe ?? false }

    var body: some View {
        Button {
            Haptic.select()
            Task { failed = !(await store.toggleSaved(spotId)) }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: saved ? "bookmark.fill" : "bookmark")
                    .buddyFont(17, .semibold).foregroundStyle(Color.verde900)
                    .frame(width: 20, height: 20)
                Text(failed ? "Sin conexión" : (saved ? "Guardado" : "Guardar"))
                    .buddyFont(12, .medium).foregroundStyle(Color.verde900)
            }
            .frame(maxWidth: .infinity).frame(height: 64)
            .background(Color.hueso, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.pressable)
        .disabled(store.info[spotId] == nil)
        .accessibilityLabel(saved ? "Guardado. Toca para quitar" : "Guardar lugar")
        .task(id: spotId) { await store.load(spotId) }
    }
}

/// Etiquetas en filas que se parten solas (Sobre el lugar, Formas de pago).
struct FlowLayoutTags: View {
    enum Style { case filled, outline }
    let tags: [String]
    var style: Style = .filled

    var body: some View {
        TagFlow(spacing: 8) {
            ForEach(tags, id: \.self) { t in
                Text(t).buddyFont(13, .medium).foregroundStyle(Color.verde900)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(style == .filled ? Color.salvia100 : Color.white, in: Capsule())
                    .overlay(Capsule().strokeBorder(style == .outline ? Color.border : .clear, lineWidth: 1))
            }
        }
    }
}

struct TagFlow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
    }
}
