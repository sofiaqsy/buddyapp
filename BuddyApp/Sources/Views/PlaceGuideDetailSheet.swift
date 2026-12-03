import SwiftUI
import MapKit
import PhotosUI

// MARK: – Place detail sheet (Fotos / Info / Buddies)
//
// Reemplaza la tarjeta chica que se mostraba embebida en el panel del mapa:
// esto es una ficha aparte, con sus propias pestañas — no cabía ni tenía
// sentido forzarla dentro del panel horizontal de tarjetas. Reseñas queda
// fuera a propósito: no existe ese sistema (calificar/comentar) todavía.
struct PlaceGuideDetailSheet: View {
    let place: Place
    let destinationId: String?
    let buddyPresenceText: String?
    let isFavorite: Bool
    let onToggleFavorite: () -> Void
    let onNavigate: () -> Void
    /// Embebido en el panel del mapa (no como sheet): @Environment(\.dismiss)
    /// no tiene nada que cerrar ahí, así que quién lo contiene decide qué
    /// significa "cerrar" (volver a mostrar la lista).
    let onClose: () -> Void
    /// Panel jalado hacia arriba: las fotos se ven en cuadrícula, no en carrusel.
    var expanded: Bool = false
    /// Mismo panel para elegir la ubicación de un negocio (Keyla, 21 Nov 2026):
    /// abre en Fotos y el botón principal dice "Es mi negocio".
    var actionTitle: String = "Cómo llegar"
    var actionIcon: String = "arrow.triangle.turn.up.right.circle"
    var startOnPhotos: Bool = false
    /// Negocio sin local: el botón verde abre el chat con el negocio en vez de la ruta.
    var actionOpensChat: Bool = false
    /// Pantalla completa con su propio botón de volver: sin la X (un solo cierre).
    var showsClose: Bool = true
    /// Arrastre del panel desde su parte fija (nombre, categoría, pestañas), no solo
    /// desde la barrita (Keyla, 23 Nov 2026). Lo usa cada pantalla con mapa.
    var onPanelDrag: ((CGFloat) -> Void)? = nil
    @State private var pullClosing = false
    @State private var verticalPanelDrag = false
    /// Un deslizar que empieza sobre una pestaña o "Cómo llegar" mueve el panel y
    /// NO toca el botón (Keyla, 23 Nov 2026: "it opens that section").
    @State private var panelDraggedAt: Date = .distantPast
    private var justDragged: Bool { Date().timeIntervalSince(panelDraggedAt) < 0.4 }
    @State private var contentTopY: CGFloat = 0
    @State private var dragStartedAtTop: Bool? = nil
    var onPanelDragEnd: ((CGFloat) -> Void)? = nil
    /// Solo la pestaña Productos, sin nombre ni pestañas: «Ver N» de la ficha del negocio
    /// (BusinessPageView, 2 Dic 2026).
    var productsOnly: Bool = false
    /// Alto mínimo del detalle en el mapa: igual en todas las pestañas.
    static let minHeight: CGFloat = 258
    /// El dueño viendo SU lugar desde Mi negocio: mismo panel, con lo editable.
    @Environment(\.businessEdit) private var businessEdit
    private var editCtx: BusinessEditContext? {
        guard let e = businessEdit, e.spotId.lowercased() == place.id.uuidString.lowercased() else { return nil }
        return e
    }

    private enum Tab: String, CaseIterable {
        case info = "Información", fotos = "Fotos", productos = "Productos", buddies = "Buddies"
        /// Pestañas visibles: Buddies queda oculta en Villa Rica V1.
        static var visible: [Tab] { HomeRowsView.showsBuddyTools ? allCases : [.info, .fotos, .productos] }
        var icon: String {
            switch self {
            case .fotos:   return "photo.on.rectangle"
            case .info:    return "info.circle"
            case .productos: return "bag"
            case .buddies: return "person.2"
            }
        }
    }
    @State private var tab: Tab = .info
    @State private var userPickedTab = false
    /// Lugar para el que ya se eligió la pestaña inicial.
    @State private var tabPlaceId: UUID? = nil
    /// Mismo orden para todos los negocios, como en el rediseño (Keyla, 1 Dic 2026):
    /// Ahora Información · Fotos · Productos, abre en Información (Keyla, 2 Dic 2026).
    private var noProducts: Bool { (productsState == .loaded || productsState == .notLinked || productsState == .failed) && products.isEmpty }
    private var visibleTabs: [Tab] {
        Tab.visible
    }
    @State private var products: [FincasProduct] = []
    @State private var productToRemove: FincasProduct? = nil
    @State private var archivingProductId: String? = nil
    @State private var productRemoveError: String? = nil
    @State private var productsState: ProductsState = .idle
    private enum ProductsState { case idle, loading, loaded, notLinked, failed }

    @State private var gallery: APIPlaceGallery?
    @State private var isLoadingGallery = true
    @State private var buddies: [APIPlaceBuddy] = []
    @State private var isLoadingBuddies = true
    @State private var showFullGallery = false
    /// La foto con la que se abrió el visor a pantalla completa.
    @State private var visorFoto: VisorFotoInicio? = nil
    @Namespace private var photoZoom
    /// La foto que se ve: al cerrar vuelve a su miniatura (zoom nativo, iOS 18+).
    @State private var zoomUrl: String? = nil
    /// Alto real del contenido de la pestaña abierta (ver el ScrollView).
    @State private var altoContenido: CGFloat = 0

    /// Una foto en la fila, sabiendo de quién es y qué página ocupa. La fila
    /// necesita las tres cosas juntas: la URL para pintarla, el dueño para
    /// ordenar y decidir si se puede borrar, y la página para pedir el borrado.
    struct GalleryPhoto: Identifiable {
        let url: String
        let journeyId: String
        let pageIndex: Int?
        /// UUID de la página en el libro. Estable; es por donde va el borrado.
        /// Nil en fotos publicadas antes de la migración, que solo tienen índice.
        let clientPageId: String?
        let isMine: Bool
        var id: String { "\(journeyId)#\(clientPageId ?? pageIndex.map(String.init) ?? url)" }
        /// Se puede borrar si el servidor dio con qué referirse a ella.
        var isDeletable: Bool { clientPageId != nil || pageIndex != nil }
    }

    /// Fotos del lugar con LAS MÍAS PRIMERO. Un buddy entra a esta ficha a ver
    /// cómo quedó lo que aportó, y con orden estricto por recencia lo suyo se
    /// pierde entre lo de todos. El resto conserva el orden que trae el server.
    private var galleryPhotos: [GalleryPhoto] {
        let me = Session.travelerId
        let visits = gallery?.visits ?? []
        let flatten: (APIPlaceVisit) -> [GalleryPhoto] = { visit in
            let mine = visit.travelerId != nil && visit.travelerId == me
            // photoPages cuando el server la manda; si no, las URLs sueltas y
            // sin página — se ven igual, solo que no se pueden borrar.
            if let pages = visit.photoPages, !pages.isEmpty {
                return pages.map { GalleryPhoto(url: $0.url, journeyId: visit.journeyId,
                                                pageIndex: $0.pageIndex, clientPageId: $0.clientPageId,
                                                isMine: mine) }
            }
            return visit.photos.map { GalleryPhoto(url: $0, journeyId: visit.journeyId,
                                                   pageIndex: nil, clientPageId: nil, isMine: mine) }
        }
        return visits.filter { $0.travelerId == me }.flatMap(flatten)
             + visits.filter { $0.travelerId != me }.flatMap(flatten)
    }

    /// Fotos del dueño primero (la portada), luego las de los visitantes: así el
    /// visor recorre todo en el mismo orden que la fila (Keyla, 22 Nov 2026).
    @ObservedObject private var ownerStore = OwnerPhotoStore.shared
    private var ownerUrls: [String] { ownerStore.photos(place.id.uuidString.lowercased()).map(\.url) }
    private var allPhotos: [String] {
        let gallery = galleryPhotos.map(\.url)
        return ownerUrls + gallery.filter { !ownerUrls.contains($0) }
    }
    private func openPhoto(_ url: String) {
        guard !justDragged else { return }
        zoomUrl = url
        presentPhotoViewer { visorFoto = VisorFotoInicio(indice: allPhotos.firstIndex(of: url) ?? 0) }
    }

    @State private var photoPendingDeletion: GalleryPhoto? = nil
    @State private var isDeletingPhoto = false

    /// Mi propia recomendación de este lugar, si soy buddy aprobado.
    ///
    /// Sale de la galería y no de una llamada aparte: cada visita ya trae
    /// traveler_id y is_buddy —que el backend calcula contra buddy_profile con
    /// verification_status='approved'—, así que las dos condiciones se leen de
    /// datos que esta vista ya tenía cargados. Su journeyId es al que se le
    /// suma la foto: la recomendación existe, no hay que crear ninguna.
    private var myBuddyRecommendation: APIPlaceVisit? {
        guard let me = Session.travelerId else { return nil }
        return gallery?.visits.first { $0.travelerId == me && $0.isBuddy == true }
    }

    @State private var editingJourney: APIJourney? = nil
    @State private var isOpeningEditor = false

    var body: some View {
        // Mismo espacio que ocupaba la lista de tarjetas (~265pt) — nada
        // aquí puede darse el lujo de respirar como en una hoja aparte.
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
            if !productsOnly {
            header

            // A media altura (desde el mapa) no van las pestañas: una vista previa de
            // los productos con «Ver todo» (diseño «Media altura», Keyla 1 Dic 2026).
            tabBar.padding(.top, 14)
            // Filtros de Fotos fijos bajo las pestañas (Keyla, 1 Dic 2026): dentro del
            // scroll del panel no recibían los toques, y así quedan a la vista.
            if tab == .fotos && editCtx == nil && !isRecommending && photosTotal > 0 {
                TagFlow(spacing: 8) {
                    photoChip("Todas · \(photosTotal)", .all)
                    if !ownerUrls.isEmpty { photoChip("El negocio", .place) }
                    if !productPhotos.isEmpty { photoChip("Productos", .products) }
                    if !travelerPhotos.isEmpty { photoChip("De viajeros", .travelers) }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 4)
            }
            }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .global)
                    .onChanged { v in
                        // Solo vertical: un toque o un deslizar de lado no mueve el panel.
                        guard abs(v.translation.height) > abs(v.translation.width) else { return }
                        if abs(v.translation.height) > 8 { panelDraggedAt = Date() }
                        onPanelDrag?(v.translation.height)
                    }
                    .onEnded { v in
                        if abs(v.translation.height) > 8 { panelDraggedAt = Date() }
                        onPanelDragEnd?(v.predictedEndTranslation.height)
                    },
                including: onPanelDrag == nil ? .subviews : .all
            )

            ScrollView {
                // Sin vista previa reducida de productos (Keyla, 1 Dic 2026): a media
                // altura el panel muestra las mismas pestañas.
                Group {
                    switch tab {
                    case .fotos:   fotosTab
                    case .info:    infoTab
                    case .productos: productosTab
                    case .buddies: buddiesTab
                    }
                }
                // Aire bajo la barra inferior dentro del contenido (no contentMargins:
                // con contenido corto el scroll se descolocaba y las pestañas dejaban
                // de responder; Keyla, 1 Dic 2026 «se siente pegajoso»).
                .padding(.bottom, 116)
                // Lo que mide el contenido de la pestaña. Con una sola fila de
                // fotos, el panel se quedaba con el alto de la lista de
                // lugares y abajo sobraba una franja vacía.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { altoContenido = $0 }
                // Traspaso contenido -> panel (Keyla, 23 Nov 2026, estilo Apple Maps):
                // abierto y con el contenido arriba del todo, seguir jalando hacia
                // abajo (el rebote pasa de 60 pt) cierra el panel.
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("panelScroll")).minY } action: { y in
                    contentTopY = y
                    guard expanded, onPanelDragEnd != nil, y > 60, !pullClosing else { return }
                    pullClosing = true
                    onPanelDragEnd?(200)
                }
            }
            // La barra inferior flota encima del panel (Keyla, 1 Dic 2026): el final
            // de cada pestaña sube por encima de ella. Margen del scroll, no del
            // contenido, para no cambiar el alto medido del panel.
            .coordinateSpace(name: "panelScroll")
            // Las fotos del dueño se cargan al abrir el panel (Keyla, 23 Nov 2026):
            // antes solo las pedía la fila de fotos, que no se dibuja si no hay
            // fotos de visitantes, y Fotos decía "Todavía no hay fotos".
            .task(id: place.id) { await ownerStore.load(place.id.uuidString.lowercased()) }
            .onChange(of: expanded) { _, _ in pullClosing = false }
            // Cerrado: deslizar en vertical sobre los productos abre el panel
            // (antes solo la barrita y el encabezado). Las filas horizontales
            // siguen desplazándose de lado: solo cuenta un gesto vertical.
            .simultaneousGesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .global)
                    .onChanged { v in
                        if dragStartedAtTop == nil { dragStartedAtTop = contentTopY >= -2 }
                        guard !expanded, abs(v.translation.height) > abs(v.translation.width) * 1.3 else { return }
                        if !verticalPanelDrag, abs(v.translation.height) > 6 { verticalPanelDrag = true }
                        if abs(v.translation.height) > 8 { panelDraggedAt = Date() }
                        onPanelDrag?(v.translation.height)
                    }
                    .onEnded { v in
                        if verticalPanelDrag || abs(v.translation.height) > 8 { panelDraggedAt = Date() }
                        verticalPanelDrag = false
                        let atTop = dragStartedAtTop ?? true
                        dragStartedAtTop = nil
                        let vertical = abs(v.translation.height) > abs(v.translation.width) * 1.3
                        if expanded {
                            // Abierto: con el contenido ya arriba, jalar hacia abajo cierra.
                            // Si estaba desplazado, el mismo gesto solo sube el contenido.
                            if vertical, atTop, v.translation.height > 50, !pullClosing {
                                pullClosing = true
                                onPanelDragEnd?(max(200, v.predictedEndTranslation.height))
                            }
                            return
                        }
                        guard vertical else { onPanelDrag?(0); return }
                        onPanelDragEnd?(v.predictedEndTranslation.height)
                    },
                including: onPanelDrag == nil ? .subviews : .all
            )
            // maxHeight y no height: el scroll pide lo que ocupa su contenido,
            // pero si no entra (la pestaña Info con texto largo) se deja
            // comprimir por el tope del panel y desplaza por dentro.
            // Abierto, el scroll ocupa todo el panel: ajustarlo al alto del contenido
            // hacía que, con contenido corto (un filtro de Fotos, Productos vacío),
            // los toques dejaran de llegar (Keyla, 1 Dic 2026).
            .frame(maxHeight: (!expanded && altoContenido > 0) ? altoContenido : nil)
            // Sin los márgenes que el scroll agrega solo por estar cerca del
            // borde de la pantalla (el hueco del indicador de inicio): el
            // panel ya termina sobre la tab bar, así que esa reserva quedaba
            // como una franja vacía debajo de las fotos.
            .contentMargins(.vertical, 0, for: .scrollContent)
            .scrollBounceBehavior(.basedOnSize)
            // Cerrado, el contenido no se desplaza (Keyla, 23 Nov 2026): al deslizar
            // hacia arriba la primera vez, la fila de productos subia detras de las
            // pestanas mientras el panel abria. Cerrado, el gesto solo mueve el panel.
            .scrollDisabled(!expanded && onPanelDrag != nil)
            // El contenido primero; el espacio en blanco solo toma lo que sobra.
            .layoutPriority(1)

            // El espacio en blanco bajo el contenido también mueve el panel
            // (Keyla, 23 Nov 2026: "make swipeable the blank space").
            if onPanelDrag != nil {
                Color.clear
                    .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 6, coordinateSpace: .global)
                            .onChanged { v in
                                guard abs(v.translation.height) > abs(v.translation.width) else { return }
                                onPanelDrag?(v.translation.height)
                            }
                            .onEnded { v in onPanelDragEnd?(v.predictedEndTranslation.height) }
                    )
            }
        }
        .padding(.top, 10)
        // id: place.id — sin esto, tocar OTRO pin sin cerrar el panel
        // actualizaba el título (lee `place` directo) pero las fotos se
        // quedaban con las del lugar anterior: un .task sin id corre UNA sola
        // vez por instancia de vista, y bottomSection reusa la misma vista al
        // cambiar selectedPlace, así que nunca volvía a pedir la galería.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .task(id: place.id) {
            // Al volver del detalle de un producto la vista reaparece: se queda en su pestaña.
            if tabPlaceId != place.id {
                tabPlaceId = place.id
                userPickedTab = false; tab = productsOnly ? .productos : (startOnPhotos || isRecommending) ? .fotos : .info
            }
            await loadProducts()
        }
        .navigationDestination(item: $ownerEditRoute) { r in FincasProductEditView(route: r) }
        .navigationDestination(item: $productRoute) { r in ProductDetailView(route: r) }
        // Al guardar en el editor, las tarjetas muestran la foto y el precio nuevos.
        .onReceive(NotificationCenter.default.publisher(for: .fincasProductsChanged)) { _ in
            Task { await loadProducts() }
        }
        .navigationDestination(item: $chatTarget) { t in BusinessChatView(target: t, pushed: true) }
        .navigationDestination(item: $travelerPost) { r in
            TripCommentsView(journey: r.journey, photoUrl: r.photoUrl, post: true, startAtComments: r.comments,
                             authorName: r.authorName, authorAvatar: r.authorAvatar)
        }
        .confirmationDialog("¿Quitar este producto?", isPresented: Binding(get: { productToRemove != nil }, set: { if !$0 { productToRemove = nil } }),
                            titleVisibility: .visible) {
            Button("Quitar producto", role: .destructive) {
                if let p = productToRemove { Task { await archiveFromPanel(p) } }
                productToRemove = nil
            }
        } message: { Text("Deja de verse en Buddy. Queda como Oculto en tu lista y puedes volver a mostrarlo.") }
        .alert("No pudimos quitarlo", isPresented: Binding(get: { productRemoveError != nil }, set: { if !$0 { productRemoveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(productRemoveError ?? "") }
        .fullScreenCover(item: $productViewer) { set in
            // Al cerrar vuelve a la tarjeta de la foto que se ve, y la fila o la
            // cuadrícula se mueve hasta ella (regla 26, Keyla, 23 Nov 2026).
            // Arrastre propio para cerrar (Keyla, 24 Nov 2026): el del sistema
            // solo responde si el visor nació de una miniatura, y al abrirse
            // solo (producto tocado en Inicio) no se podía cerrar deslizando.
            // Un solo cierre: la foto vuelve con zoom a su tarjeta. Antes se desvanecía
            // y además el zoom la traía de vuelta grande (Keyla, 26 Nov 2026: "feels weird").
            PlacePhotoViewer(photos: set.photos, inicial: set.start,
                             onShowing: { i in
                                 guard set.photos.indices.contains(i) else { return }
                                 if let id = entryFor(photo: set.photos[i]) { productShownId = id }
                             },
                             caption: { i in
                                 guard set.photos.indices.contains(i),
                                       let id = entryFor(photo: set.photos[i]),
                                       let e = productEntries.first(where: { $0.id == id }) else { return nil }
                                 var parts: [String] = []
                                 if let price = e.pres?.price { parts.append(Self.soles(price)) }
                                 if let label = e.pres?.label, !label.isEmpty { parts.append(label) }
                                 return (e.product.name, parts.isEmpty ? nil : parts.joined(separator: " · "))
                             },
                             sourceFrame: { i in
                                 guard set.photos.indices.contains(i) else { return nil }
                                 let id = entryFor(photo: set.photos[i]) ?? set.productId
                                 return PhotoFrames.shared.source(PhotoFrames.key("product-\(id)", productZoom))
                             })
        }
        .task(id: place.id) {
            isLoadingGallery = true
            isLoadingBuddies = true
            async let galleryTask: APIPlaceGallery? = try? APIClient.shared.fetchSpotGallery(spotId: place.id.uuidString)
            async let buddiesTask: [APIPlaceBuddy]? = fetchBuddiesIfPossible()
            let (g, b) = await (galleryTask, buddiesTask)
            gallery = g
            isLoadingGallery = false
            buddies = b ?? []
            isLoadingBuddies = false
        }
        .sheet(isPresented: $showFullGallery) {
            PlaceFullGallerySheet(placeName: place.name, photos: allPhotos)
        }
        .fullScreenCover(item: $visorFoto) { inicio in
            PlacePhotoViewer(photos: allPhotos, inicial: inicio.indice,
                             onShowing: { i in if allPhotos.indices.contains(i) { zoomUrl = allPhotos[i] } },
                             sourceFrame: { i in
                                 allPhotos.indices.contains(i) ? PhotoFrames.shared.source(PhotoFrames.key(allPhotos[i], photoZoom)) : nil
                             })
        }
        .fullScreenCover(item: $editingJourney) { journey in
            // publishesOnSave: acá no existe el paso posterior de "publicar el
            // trip" — la foto se suma a algo que YA está publicado, así que el
            // único gesto disponible tiene que dejarla visible.
            TripEditorSheet(journey: journey, initialPage: -1, publishesOnSave: true) {}
        }
        // Recargar con .journeyPublished y no con onDisappear del editor: el
        // cover se cierra apenas termina la edición, mientras la subida de las
        // páginas sigue en vuelo. La recarga salía antes que el POST y traía la
        // galería vieja —la foto estaba guardada pero no se veía—. La
        // notificación se emite recién cuando publishJourney terminó de subir y
        // marcar el journey.
        .confirmationDialog("¿Eliminar esta foto?",
                            isPresented: Binding(get: { photoPendingDeletion != nil },
                                                 set: { if !$0 { photoPendingDeletion = nil } }),
                            titleVisibility: .visible) {
            Button("Eliminar", role: .destructive) {
                if let photo = photoPendingDeletion { deletePhoto(photo) }
            }
            Button("Cancelar", role: .cancel) { photoPendingDeletion = nil }
        } message: {
            Text("Se quitará de este lugar para siempre.")
        }
        .onReceive(NotificationCenter.default.publisher(for: .journeyPublished)) { _ in
            Task {
                gallery = try? await APIClient.shared.fetchSpotGallery(spotId: place.id.uuidString)
            }
        }
    }

    private func fetchBuddiesIfPossible() async -> [APIPlaceBuddy]? {
        guard let destinationId else { return nil }
        return try? await APIClient.shared.fetchDestinationBuddies(id: destinationId)
    }

    // MARK: Productos (solo lectura, desde Apartalo vía buddy-core)

    @ViewBuilder
    private var productosTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch productsState {
            case .idle, .loading:
                HStack(spacing: 8) { ProgressView(); Text("Cargando productos").font(BT.footnote).foregroundStyle(Color.inkMuted) }
                    .padding(.vertical, 16)
            // El "where" en Swift solo aplica al último patrón: antes .notLinked
            // entraba siempre al primer caso (auditoría, 29 Nov 2026).
            case .notLinked where products.isEmpty && editCtx != nil,
                 .failed where products.isEmpty && editCtx != nil:
                productCardsRow
            case .notLinked where products.isEmpty, .failed where products.isEmpty:
                productsEmpty(productsState == .failed
                    ? "No pudimos cargar los productos. Intenta más tarde."
                    : "Este lugar aún no muestra sus productos en Buddy.")
            default:
                if products.isEmpty && editCtx == nil {
                    productsEmpty("Este negocio aún no tiene productos visibles.")
                } else {
                    if editCtx != nil {
                        productCardsRow
                    } else {
                        // Rediseño (Keyla, 1 Dic 2026): buscador, «Todos los productos» en dos
                        // columnas con la tarjeta para preguntar al final, y la nota de compra.
                        productSearchField
                        Text("Todos los productos").buddyFont(17, .bold).foregroundStyle(Color.verde900)
                            .padding(.top, 6)
                        let half = (UIScreen.main.bounds.width - 40 - 12) / 2
                        LazyVGrid(columns: [GridItem(.fixed(half), spacing: 12, alignment: .top),
                                            GridItem(.fixed(half), spacing: 12, alignment: .top)],
                                  alignment: .leading, spacing: 16) {
                            ForEach(productEntries, id: \.id) { e in productCard(e.product, pres: e.pres, side: half).id(e.id) }
                            askOtherProductCard.frame(height: half)
                        }
                        .modifier(FollowProductViewer(shownId: productShownId, active: productViewer != nil))
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "info.circle").buddyFont(14).foregroundStyle(Color.inkMuted)
                            Text(isServiceBusiness
                                 ? "Pides la reserva y el negocio la confirma por chat. Pagas directamente al negocio."
                                 : "Pide por el chat y recoge en el negocio. Pagas directamente al negocio.")
                                .buddyFont(13).foregroundStyle(Color.inkMuted)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.salvia50, in: RoundedRectangle(cornerRadius: 14))
                        .padding(.top, 8)
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    @State private var chatTarget: BusinessChatTarget? = nil
    @State private var travelerPost: TripPostRoute? = nil

    /// Buscar en los productos de este negocio.
    private var productSearchField: some View {
        HStack(spacing: 10) {
            BuddyIcon(name: .buscar, size: 18, color: .inkMuted, duotone: false)
            TextField("Buscar en \(readableBusinessName(place.name))", text: $productQuery)
                .buddyFont(15).autocorrectionDisabled()
            if !productQuery.isEmpty {
                Button { productQuery = "" } label: {
                    BuddyIcon(name: .cerrar, size: 14, color: .inkMuted, duotone: false)
                }
                .buttonStyle(.plain).accessibilityLabel("Borrar búsqueda")
            }
        }
        .padding(.horizontal, 16).frame(height: 46)
        .background(Color.hueso, in: Capsule())
        .padding(.bottom, 6)
    }

    /// «¿Buscas otro producto?»: pregunta al negocio por lo que no ves.
    private var askOtherProductCard: some View {
        Button { openBusinessChat() } label: {
            VStack(spacing: 6) {
                BuddyIcon(name: .consultar, size: 22, duotone: false)
                Text("¿Buscas otro producto?").buddyFont(15, .semibold).foregroundStyle(Color.verde900)
                Text("Pregunta al negocio por lo que no ves aquí").buddyFont(13).foregroundStyle(Color.inkMuted)
            }
            .multilineTextAlignment(.center)
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }

    /// "Preguntar al negocio": abre el chat con una tarjeta del lugar.
    private func openBusinessChat() {
        chatTarget = BusinessChatTarget(spotId: place.id.uuidString.lowercased(), title: place.name,
                                        card: BizCard(kind: "place", title: place.name,
                                                      subtitle: place.categoryName,
                                                      spotId: place.id.uuidString.lowercased()),
                                        photoUrl: place.coverUrl, category: place.categoryName)
    }

    /// Escribir al negocio y Compartir, como en el diseño (sin «Guardar» hasta tener lugares guardados).
    private var infoActions: some View {
        HStack(spacing: 10) {
            if productsState == .loaded {
                infoActionButton("Escribir", icon: .consultar) { openBusinessChat() }
            }
            // Guardar (migración 043): solo cuentas con sesión; el invitado no lo ve.
            if Session.isVerified {
                SaveSpotButton(spotId: place.id.uuidString.lowercased())
            }
            ShareLink(item: "\(place.name) en Villa Rica: https://maps.google.com/?q=\(place.latitude),\(place.longitude)") {
                VStack(spacing: 6) {
                    BuddyIcon(name: .compartir, size: 20, duotone: false)
                    Text("Compartir").buddyFont(12, .medium).foregroundStyle(Color.verde900)
                }
                .frame(maxWidth: .infinity).frame(height: 64)
                .background(Color.hueso, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }


    private func infoActionButton(_ title: String, icon: BuddyIconName, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                BuddyIcon(name: icon, size: 20, duotone: false)
                Text(title).buddyFont(12, .medium).foregroundStyle(Color.verde900)
            }
            .frame(maxWidth: .infinity).frame(height: 64)
            .background(Color.hueso, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.pressable)
    }

    private var askBusinessButton: some View {
        Button {
            openBusinessChat()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .buddyFont(13, .semibold)
                    .foregroundStyle(Color.brand)
                    .frame(width: 30, height: 30)
                    .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pregúntale al negocio").font(BT.footnoteBold).foregroundStyle(Color.ink)
                    Text("Horario, precios o lo que necesites saber").font(BT.caption1).foregroundStyle(Color.inkMuted)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .buddyFont(12, .semibold).foregroundStyle(Color.brand)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func askAbout(_ p: FincasProduct) {
        let shown = (p.presentations ?? []).filter { $0.visible != false }
        let first = shown.first
        chatTarget = BusinessChatTarget(
            spotId: place.id.uuidString.lowercased(), title: place.name,
            card: BizCard(kind: "product", title: p.name, subtitle: first?.label,
                          price: first?.price.map(BuddyFormat.price),
                          imageUrl: p.coverUrl, productId: p.id),
            photoUrl: place.coverUrl, category: place.categoryName)
    }

    private func productsEmpty(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "bag").foregroundStyle(Color.brand)
                .frame(width: 34, height: 34).background(Color.paleSage, in: RoundedRectangle(cornerRadius: 10))
            Text(text).font(BT.footnote).foregroundStyle(Color.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
    }

    /// Toda la tarjeta pregunta por el producto; el ícono de chat va junto al
    /// nombre, como parte de la tarjeta (Keyla, 20 Nov 2026: el botón suelto
    /// se veía "fuera de lugar").
    /// Productos como tarjetas en fila, del tamaño de "Añadir producto" (Keyla, 21 Nov
    /// 2026): foto y precio debajo; la burbuja en la esquina abre el chat.
    // Abierto a pantalla completa: los productos llenan la pantalla en una
    // cuadrícula de 3 (Keyla, 23 Nov 2026); cerrado, la fila de siempre.
    @ViewBuilder
    private var productCardsRow: some View {
        if expanded {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(cardSide), spacing: 8, alignment: .top), count: 3),
                      alignment: .leading, spacing: 14) {
                if let ctx = editCtx {
                    NavigationLink(value: FincasProductRoute(farmId: ctx.businessId, product: nil)) {
                        DashedAddTile(title: "Añadir producto", side: cardSide)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(productEntries, id: \.id) { e in productCard(e.product, pres: e.pres).id(e.id) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(FollowProductViewer(shownId: productShownId, active: productViewer != nil))
        } else {
            productCardsScroll
        }
    }

    private var productCardsScroll: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 8) {
                if let ctx = editCtx {
                    NavigationLink(value: FincasProductRoute(farmId: ctx.businessId, product: nil)) {
                        DashedAddTile(title: "Añadir producto", side: cardSide)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(productEntries, id: \.id) { e in productCard(e.product, pres: e.pres).id(e.id) }
            }
            .modifier(FollowProductViewer(shownId: productShownId, active: productViewer != nil))
        }
        .scrollClipDisabled()
        // Al deslizar hacia arriba la fila no se mueve de lado (Keyla, 23 Nov 2026):
        // si las tarjetas caben no rebota, y durante un gesto vertical se queda quieta.
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollDisabled(verticalPanelDrag)
    }

    /// Precio de la tarjeta: el de la presentación visible; con varias, "desde" el menor.
    private func priceText(_ p: FincasProduct) -> String? {
        let prices = (p.presentations ?? []).filter { $0.visible != false }.compactMap(\.price)
        guard let low = prices.min() else { return nil }
        let txt = Self.soles(low)
        return Set(prices).count > 1 ? "Desde \(txt)" : txt
    }

    /// "S/ 20" si es entero, "S/ 25.90" si no: corto para la tarjeta de 115 pt.
    static func soles(_ v: Double) -> String {
        BuddyFormat.priceShort(v)
    }

    /// Precio de la tarjeta en dos tamaños (Keyla, 23 Nov 2026: "Desde S/ 20...." se cortaba).
    @ViewBuilder
    private func priceLabel(_ p: FincasProduct) -> some View {
        let prices = (p.presentations ?? []).filter { $0.visible != false }.compactMap(\.price)
        if let low = prices.min() {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if Set(prices).count > 1 {
                    Text("Desde").font(BT.caption1).foregroundStyle(Color.inkMuted)
                }
                Text(Self.soles(low)).font(BT.footnoteBold).foregroundStyle(Color.brand)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    /// Una tarjeta por PRESENTACIÓN (Keyla, 23 Nov 2026: "show each presentation"):
    /// 250 g y 1 kg del mismo café son dos tarjetas con su foto y su precio.
    private struct ProductEntry { let id: String; let product: FincasProduct; let pres: FincasProduct.Presentation? }
    @State private var productQuery = ""

    private var productEntries: [ProductEntry] {
        // Buscar dentro del negocio (rediseño, Keyla 1 Dic 2026): sin tildes ni mayúsculas.
        let q = productQuery.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es"))
            .trimmingCharacters(in: .whitespaces)
        let source = q.isEmpty ? products : products.filter {
            $0.name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es")).contains(q)
        }
        let all = source.flatMap { p -> [ProductEntry] in
            let shown = (p.presentations ?? []).filter { $0.visible != false }
            if shown.isEmpty { return [ProductEntry(id: p.id, product: p, pres: nil)] }
            return shown.map { ProductEntry(id: "\(p.id)-\($0.id)", product: p, pres: $0) }
        }
        // El producto tocado en Inicio va primero (Keyla, 23 Nov 2026).
        guard let f = focusEntryId, let i = all.firstIndex(where: { $0.id == f }) else { return all }
        var out = all; out.insert(out.remove(at: i), at: 0); return out
    }

    /// Producto que se tocó en "Productos locales" para abrir este lugar.
    @State private var focusEntryId: String? = ProductFocus.take()
    @State private var focusViewerOpened = false

    /// Tocar un producto en Inicio abre el lugar con ese producto primero y,
    /// encima, su foto a pantalla completa (Keyla, 24 Nov 2026). Una sola vez:
    /// al cerrar el visor queda la ficha con el producto primero.
    private func openFocusedProductViewer() {
        guard !focusViewerOpened, let f = focusEntryId,
              let e = productEntries.first(where: { $0.id == f }) else { return }
        focusViewerOpened = true
        let all = allProductPhotos
        guard !all.isEmpty else { return }
        let cover = presCover(e.product, e.pres)
        let start = cover.flatMap { c in all.firstIndex(of: c) } ?? 0
        // Un instante para que la tarjeta exista y el visor crezca desde ella.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            productShownId = entryId(e.product, e.pres)
            presentPhotoViewer { productViewer = ProductPhotoSet(photos: all, productId: e.product.id, start: start) }
        }
    }

    private func presCover(_ p: FincasProduct, _ pr: FincasProduct.Presentation?) -> String? {
        guard let pr else { return p.coverUrl }
        let own = pr.photos?.first?.url ?? pr.photoUrl
        return (own?.isEmpty == false ? own : nil) ?? p.coverUrl
    }

    /// Cerrado, la tarjeta es un poco más chica para que nombre y precio entren sin
    /// agrandar el panel (Keyla, 23 Nov 2026: espacio de más en Fotos).
    /// Mismo tamaño abierto y cerrado (Keyla, 23 Nov 2026).
    private var cardSide: CGFloat { 114 }
    /// La fila de fotos usa el mismo alto que una tarjeta de producto con su
    /// nombre y precio: así el panel no deja espacio vacío en Fotos.
    private var photoRowHeight: CGFloat { 160 }

    /// La tarjeta del negocio para ProductDetailView: la de memoria o una mínima.
    private var detailCard: APIPlaceCard? {
        let id = place.id.uuidString.lowercased()
        if let c = SpotsStore.shared.spots.first(where: { $0.id.lowercased() == id })
            ?? SavedStore.shared.places.first(where: { $0.id.lowercased() == id }) { return c }
        var json: [String: Any] = ["id": id, "name": place.name, "photoCount": 0, "isNew": false, "buddyCount": 0, "buddies": []]
        if let c = place.categoryName { json["category"] = c }
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(APIPlaceCard.self, from: data)
    }

    private var isServiceBusiness: Bool { HomeRowsView.isServiceCategory(place.categoryName) }

    private func productCard(_ p: FincasProduct, pres: FincasProduct.Presentation? = nil, side: CGFloat? = nil) -> some View {
        let cardSide = side ?? self.cardSide
        let photos = productPhotos(p)
        let cover = presCover(p, pres)
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                // Un deslizar que empezó sobre la foto mueve el panel, no la abre.
                guard !justDragged else { return }
                // Viajero: el mismo detalle de producto o servicio que en Inicio;
                // el visor de fotos se abre desde ese detalle (Keyla, 2 Dic 2026).
                if editCtx == nil, let card = detailCard {
                    productRoute = ProductDetailRoute(card: card, product: p, presId: pres?.id)
                    return
                }
                // La foto siempre abre el visor para el dueño; editar es
                // solo con el lápiz (Keyla, 23 Nov 2026).
                if !photos.isEmpty {
                    // Como en un perfil (Keyla, 23 Nov 2026): el visor sigue con los
                    // demás productos al pasar la última foto de este. Abre en la
                    // foto de esta presentación.
                    let all = allProductPhotos
                    let start = cover.flatMap { c in all.firstIndex(of: c) } ?? 0
                    productShownId = entryId(p, pres)
                    presentPhotoViewer { productViewer = ProductPhotoSet(photos: all, productId: p.id, start: start) }
                } else if editCtx != nil { Task { await openOwnerEditor(p, pres: pres) } } else { askAbout(p) }
            } label: {
                CachedImage(urlString: cover) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    Image(systemName: "bag").foregroundStyle(Color.brand)
                }
                .frame(width: cardSide, height: cardSide)
                .background(Color.paleSage)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .photoZoomSource(id: "product-\(entryId(p, pres))", in: productZoom, cornerRadius: 10)
            .accessibilityLabel(pres.map { "\(p.name), \($0.label)" } ?? p.name)
            // Guardar el producto (Yo · Guardados, migración 049). Solo visitantes.
            // Sin Guardar en la tarjeta: se guarda desde el detalle (Keyla, 2 Dic 2026).
            .overlay(alignment: .topTrailing) {
                Button {
                    guard !justDragged else { return }
                    if editCtx != nil { Task { await openOwnerEditor(p, pres: pres) } } else { askAbout(p) }
                } label: {
                    Group {
                        if openingProductId == p.id { ProgressView().controlSize(.small) }
                        else {
                            Image(systemName: editCtx != nil ? "pencil" : "bubble.left.and.text.bubble.right")
                                .buddyFont(11, .semibold).foregroundStyle(Color.brand)
                        }
                    }
                    .frame(width: 30, height: 30)
                    .background(Color.surface, in: Circle())
                    .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                    .padding(6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(editCtx != nil ? "Editar \(p.name)" : "Preguntar por \(p.name)")
            }
            // Nombre y precio bajo la foto (Keyla, 23 Nov 2026).
            Text(p.name).font(BT.caption1).foregroundStyle(Color.ink).lineLimit(1)
            if let pres {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if let price = pres.price {
                        Text(Self.soles(price)).font(BT.footnoteBold).foregroundStyle(Color.brand)
                    }
                    if !pres.label.isEmpty {
                        Text(pres.label).font(BT.caption1).foregroundStyle(Color.inkMuted)
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.8)
            } else {
                priceLabel(p)
            }
        }
        .frame(width: cardSide, alignment: .leading)
        .opacity(archivingProductId == p.id ? 0.5 : 1)
        .overlay { if archivingProductId == p.id { ProgressView().tint(Color.brand) } }
        .contextMenu {
            if editCtx != nil {
                Button(role: .destructive) { productToRemove = p } label: { Label("Quitar producto", systemImage: "trash") }
            }
        }
    }

    private func archiveFromPanel(_ p: FincasProduct) async {
        guard let ctx = editCtx else { return }
        archivingProductId = p.id
        defer { archivingProductId = nil }
        do {
            try await FincasAuth.archiveProduct(farmId: ctx.businessId, productId: p.id)
            products.removeAll { $0.id == p.id }
            Haptic.success()
            NotificationCenter.default.post(name: .fincasProductsChanged, object: ctx.businessId)
        } catch {
            productRemoveError = error.localizedDescription
        }
    }

    private func productRow(_ p: FincasProduct) -> some View {
        let shown = (p.presentations ?? []).filter { $0.visible != false }
        let photos = productPhotos(p)
        return HStack(alignment: .top, spacing: 12) {
            // La foto abre el mismo visor de pantalla completa que las demás fotos.
            Button {
                if !photos.isEmpty { presentPhotoViewer { productViewer = ProductPhotoSet(photos: photos, productId: p.id) } }
            } label: {
                CachedImage(urlString: p.coverUrl) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    Image(systemName: "bag").foregroundStyle(Color.brand)
                }
                .frame(width: 64, height: 64)
                .background(Color.paleSage)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .photoZoomSource(id: "product-\(p.id)", in: productZoom, cornerRadius: 12)
            .disabled(photos.isEmpty)
            .accessibilityLabel("Ver fotos de \(p.name)")
            Button { askAbout(p) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(p.name).font(BT.footnoteBold).foregroundStyle(Color.ink)
                            .lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Image(systemName: "bubble.left.and.text.bubble.right")
                            .buddyFont(12, .semibold).foregroundStyle(Color.brand)
                            .frame(width: 32, height: 32)
                            .background(Color.sageTint, in: Circle())
                    }
                    ForEach(shown) { pr in
                        HStack {
                            Text(pr.label).font(BT.caption1).foregroundStyle(Color.inkMuted)
                            Spacer()
                            if let price = pr.price {
                                Text(BuddyFormat.price(price)).font(BT.footnoteBold).foregroundStyle(Color.brand)
                            }
                        }
                    }
                    Text("Toca para preguntar").font(BT.caption1).foregroundStyle(Color.inkMuted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Preguntar por \(p.name)")
        }
        .padding(12)
        .background(Color.canvas, in: RoundedRectangle(cornerRadius: 14))
    }

    struct ProductPhotoSet: Identifiable { let id = UUID(); let photos: [String]; var productId: String = ""; var start: Int = 0 }

    /// Fotos de todos los productos, en el orden de las tarjetas y sin repetir.
    private var allProductPhotos: [String] {
        var out: [String] = []
        for e in productEntries {
            // Una foto por tarjeta, la misma que se ve en el panel (Keyla, 24 Nov
            // 2026): antes salían también la portada y las demás fotos del producto.
            if let u = presCover(e.product, e.pres), !u.isEmpty, !out.contains(u) { out.append(u) }
        }
        return out
    }
    @State private var productViewer: ProductPhotoSet? = nil
    /// Viajero: la tarjeta abre el mismo detalle de Inicio (Keyla, 2 Dic 2026).
    @State private var productRoute: ProductDetailRoute? = nil
    @State private var productShownId: String? = nil
    @State private var ownerEditRoute: FincasProductRoute? = nil
    @State private var openingProductId: String? = nil

    /// El editor necesita la versión del dueño (stock, estado, fotos): se pide a
    /// la tienda y se abre el mismo "Editar producto" de Negocio > Productos.
    private func openOwnerEditor(_ p: FincasProduct, pres: FincasProduct.Presentation? = nil) async {
        guard let ctx = editCtx, openingProductId == nil else { return }
        openingProductId = p.id
        defer { openingProductId = nil }
        if let page = try? await FincasAuth.products(farmId: ctx.businessId, offset: 0, limit: 50),
           let mine = page.items.first(where: { $0.id == p.id }) {
            ownerEditRoute = FincasProductRoute(farmId: ctx.businessId, product: mine, focusPresentationId: pres?.id)
        } else {
            productRemoveError = "No pudimos abrir el producto. Revisa tu conexión."
        }
    }

    private func entryId(_ p: FincasProduct, _ pr: FincasProduct.Presentation?) -> String {
        pr.map { "\(p.id)-\($0.id)" } ?? p.id
    }

    /// La tarjeta a la que pertenece una foto: primero la de su presentación,
    /// si no, la primera tarjeta de su producto.
    private func entryFor(photo url: String) -> String? {
        if let e = productEntries.first(where: { presCover($0.product, $0.pres) == url }) { return e.id }
        return productEntries.first(where: { productPhotos($0.product).contains(url) })?.id
    }
    /// Las fotos de un producto crecen desde su miniatura y vuelven a ella (iOS 18+).
    @Namespace private var productZoom

    /// Todas las fotos del producto, sin repetir: portada y las de cada presentación.
    private func productPhotos(_ p: FincasProduct) -> [String] {
        var out: [String] = []
        var all: [String?] = [p.coverUrl]
        for pr in p.presentations ?? [] {
            all += (pr.photos ?? []).map { Optional($0.url) }
            all.append(pr.photoUrl)
        }
        for u in all { if let u, !u.isEmpty, !out.contains(u) { out.append(u) } }
        return out
    }

    private func loadProducts() async {
        productsState = .loading
        do {
            let page = try await APIClient.shared.fetchSpotProducts(spotId: place.id.uuidString.lowercased())
            products = page.items
            productsState = page.linked == false ? .notLinked : .loaded
            // Con productos, la ficha abre en Productos; sin ellos, en Información.
            // Sin productos abre en Fotos (Keyla, 24 Nov 2026).
            if products.isEmpty && !userPickedTab && tab == .productos && !productsOnly { tab = .info }
            openFocusedProductViewer()
        } catch {
            dlog("🛍️ [PlaceProducts] \(error)")
            products = []
            if !userPickedTab && tab == .productos && !productsOnly { tab = .info }
            // Integración apagada (404) o sin dueño: se muestra como "aún no muestra productos".
            productsState = .notLinked
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            // La categoría va justo bajo el nombre (Keyla, 23 Nov 2026).
            VStack(alignment: .leading, spacing: 2) {
                Text(readableBusinessName(place.name))
                    .font(.system(.title3).weight(.bold))
                    .foregroundStyle(Color.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                if let cat = place.categoryName {
                    HStack(spacing: 6) {
                        CategoryGlyph(category: cat, size: 16, color: .inkMuted)
                        Text(cat)
                            .font(BT.caption1)
                            .foregroundStyle(Color.inkMuted)
                            .lineLimit(1)
                    }
                }
                // «● Abierto · Cierra a las …» del rediseño (Keyla, 1 Dic 2026).
                PlaceOpenStatus(spotId: place.id.uuidString.lowercased())
            }
            Spacer(minLength: 8)

            // Sin local físico no hay botón verde (Keyla, 22 Nov 2026): se pregunta
            // con la burbuja de cada producto o en Información.
            // Lugar turístico: sin «Cómo llegar» en ninguna ficha (Keyla, 3 Dic 2026).
            if !actionOpensChat && !(actionTitle == "Cómo llegar"
                && HomeRowsView.touristCategories.contains(place.categoryName ?? "")) {
            Button {
                guard !justDragged else { return }
                Haptic.light()
                if actionOpensChat { openBusinessChat() } else { onNavigate() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: actionIcon)
                        .buddyFont(13, .semibold)
                    Text(actionTitle)
                        .font(BT.footnoteBold)
                }
                .foregroundStyle(Color.inkInverse)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(Color.brand))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("\(actionTitle): \(place.name)")
            }

            if showsClose {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .buddyFont(12, .semibold)
                    .foregroundStyle(Color.brand)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.sageTint))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Cerrar")
            }
        }
        .padding(.horizontal, 20)
    }

    // MARK: Tab bar

    // Ligera a propósito: las fotos son las protagonistas, no la navegación.
    // Sin iconos, sin conteo en la etiqueta — el número vive en el contenido
    // de cada pestaña, no compitiendo aquí arriba.
    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(visibleTabs, id: \.self) { t in
                Button {
                    guard !justDragged else { return }
                    Haptic.select()
                    tab = t
                    userPickedTab = true
                } label: {
                    VStack(spacing: 6) {
                        Text(t.rawValue)
                            .buddyFont(13, .semibold)
                            .foregroundStyle(tab == t ? Color.brand : Color.inkMuted)
                        Rectangle()
                            .fill(tab == t ? Color.brand : Color.clear)
                            .frame(height: 1.5)
                    }
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                // VoiceOver dice cuál pestaña está elegida (y las pruebas lo leen).
                .accessibilityAddTraits(tab == t ? .isSelected : [])
            }
        }
        .padding(.horizontal, 8)
        .overlay(alignment: .bottom) { Divider() }
    }

    // MARK: Fotos

    /// Mismo tamaño que las miniaturas para no romper la fila, y primero: es la
    /// acción, no una foto más.
    /// Al elegir la ubicación de un negocio no se añaden fotos (Keyla, 21 Nov 2026):
    /// sin la tarjeta ni su hueco en la cuadrícula.
    // Solo el dueño del negocio sube fotos aquí (Keyla, 23 Nov 2026: "I'm not
    // Citizen"). Antes también podía quien había recomendado el lugar.
    private var canAddPhoto: Bool { (!startOnPhotos && editCtx != nil) || isRecommending }
    /// Abierto desde "Recomendar un lugar": invita a subir fotos de una vez.
    @Environment(\.recommendPhotosPlaceId) private var recommendPlaceId
    private var isRecommending: Bool {
        recommendPlaceId?.lowercased() == place.id.uuidString.lowercased()
    }

    @ViewBuilder
    private var addPhotoTile: some View {
        if let ctx = editCtx {
            // Dueño en Mi negocio: una sola "Añadir foto", y sus fotos detrás.
            BusinessAddPhotoTile(ctx: ctx)
        } else if isRecommending {
            // Recomendar: la misma tarjeta del dueño, directo al selector de fotos.
            RecommendAddPhotoTile(spotId: place.id.uuidString.lowercased(), side: cardSide, height: photoRowHeight)
        } else if canAddPhoto, let mine = myBuddyRecommendation {
            Button {
                Haptic.medium()
                guard !isOpeningEditor else { return }
                isOpeningEditor = true
                Task {
                    // El editor necesita el APIJourney completo (tripId incluido,
                    // que publishJourney manda); la galería solo trae su id.
                    let journey = try? await APIClient.shared.fetchJourney(id: mine.journeyId)
                    await MainActor.run {
                        isOpeningEditor = false
                        editingJourney = journey
                    }
                }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.surface)
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    if isOpeningEditor {
                        ProgressView().tint(Color.inkMuted)
                    } else {
                        VStack(spacing: 6) {
                            Image(systemName: "plus")
                                .buddyFont(20, .light)
                                .foregroundStyle(Color.brand)
                            Text("Añadir foto")
                                .buddyFont(11)
                                .foregroundStyle(Color.inkMuted)
                        }
                    }
                }
                .frame(width: cardSide, height: photoRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func deletePhoto(_ photo: GalleryPhoto) {
        guard photo.isDeletable, !isDeletingPhoto else { return }
        photoPendingDeletion = nil
        isDeletingPhoto = true
        Task {
            do {
                // El libro local también se toca: sigue siendo lo que se sube al
                // publicar, así que una página que quede en disco volvería.
                if let clientPageId = photo.clientPageId, let uuid = UUID(uuidString: clientPageId) {
                    try await APIClient.shared.deleteJourneyPage(journeyId: photo.journeyId, clientPageId: clientPageId)
                    await MainActor.run { MemoirPersistence.shared.removePage(id: uuid, journeyId: photo.journeyId) }
                } else if let pageIndex = photo.pageIndex {
                    // Foto anterior a client_page_id: no queda otra que el índice.
                    try await APIClient.shared.deleteJourneyPage(journeyId: photo.journeyId, pageIndex: pageIndex)
                    await MainActor.run { MemoirPersistence.shared.removePublishedPage(at: pageIndex, journeyId: photo.journeyId) }
                }
                gallery = try? await APIClient.shared.fetchSpotGallery(spotId: place.id.uuidString)
                await MainActor.run {
                    Haptic.success()
                    // Solo esta foto. Su URL ya no va a aparecer en ninguna
                    // lista, pero la ruta en Storage se recicla —page_N.jpg con
                    // upsert—, así que dejarla cacheada haría que una futura
                    // foto en ese mismo índice se pintara con esta.
                    dlog("🗑️ [deletePhoto] borrada \(photo.url)")
                    if let url = URL(string: photo.url) { ImageCache.shared.remove(url) }
                    // El Home y el perfil muestran estas mismas fotos y no
                    // tienen forma de enterarse solos: sin este aviso la foto
                    // borrada seguía ahí hasta el próximo arranque.
                    NotificationCenter.default.post(name: .placePhotosChanged, object: photo.journeyId)
                }
            } catch {
                dlog("❌ [deletePhoto] journey=\(photo.journeyId) page=\(photo.clientPageId ?? photo.pageIndex.map(String.init) ?? "?"): \(error)")
            }
            await MainActor.run { isDeletingPhoto = false }
        }
    }

    @ViewBuilder
    private var fotosTab: some View {
        // Visitante: ficha de fotos del rediseño (Keyla, 1 Dic 2026). El dueño y
        // «Recomendar» siguen con su fila para añadir fotos.
        if editCtx == nil && !isRecommending {
            visitorPhotos
        } else {
            ownerFotosTab
        }
    }

    // MARK: Fotos del visitante (diseño «Ficha del negocio · Fotos»)

    private enum PhotoFilter: Hashable { case all, place, products, travelers }
    @State private var photoFilter: PhotoFilter = .all

    private struct TravelerPhoto: Identifiable {
        let photo: GalleryPhoto; let name: String?; let date: Date?
        var id: String { photo.url }
    }
    private var travelerPhotos: [TravelerPhoto] {
        let byJourney = Dictionary((gallery?.visits ?? []).map { ($0.journeyId, $0) }, uniquingKeysWith: { a, _ in a })
        return galleryPhotos.filter { !ownerUrls.contains($0.url) }.map { g in
            let v = byJourney[g.journeyId]
            return TravelerPhoto(photo: g, name: v?.traveler?.fullName, date: v?.createdAt)
        }
    }
    /// Una foto por producto o presentación, sin repetir.
    private var productPhotos: [(url: String, entry: ProductEntry)] {
        var seen = Set<String>(); var out: [(url: String, entry: ProductEntry)] = []
        for e in productEntries {
            if let u = presCover(e.product, e.pres), !u.isEmpty, seen.insert(u).inserted { out.append((u, e)) }
        }
        return out
    }
    private var photosTotal: Int { ownerUrls.count + productPhotos.count + travelerPhotos.count }
    private func shows(_ f: PhotoFilter) -> Bool { photoFilter == .all || photoFilter == f }

    @ViewBuilder
    private var visitorPhotos: some View {
        let w = UIScreen.main.bounds.width - 40
        VStack(alignment: .leading, spacing: 24) {
            if isLoadingGallery && photosTotal == 0 {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 30)
            } else {
                if shows(.place) && !ownerUrls.isEmpty { placePhotosSection(width: w) }
                if shows(.products) && !productPhotos.isEmpty { productPhotosSection(width: w) }
                if shows(.travelers) && !travelerPhotos.isEmpty { travelerPhotosSection(width: w) }

                if photosTotal == 0 {
                    Text("Todavía no hay fotos de este lugar")
                        .buddyFont(15).foregroundStyle(Color.inkMuted)
                        .frame(maxWidth: .infinity).padding(.top, 8)
                }

                if Session.isVerified {
                    TravelerPhotoUploadCard(spotId: place.id.uuidString.lowercased(), placeName: place.name) {
                        gallery = try? await APIClient.shared.fetchSpotGallery(spotId: place.id.uuidString)
                    }
                }
                if !ownerUrls.isEmpty || photosTotal > 0 {
                    Text("El negocio elige su foto de portada. Las fotos de viajeros salen de sus publicaciones.")
                        .buddyFont(12).foregroundStyle(Color.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
    }

    /// Chip de filtro de Fotos.
    private func photoChip(_ title: String, _ f: PhotoFilter) -> some View {
        FilterChip(title: title, selected: photoFilter == f) { pickPhotoFilter(f) }
    }

    private func pickPhotoFilter(_ f: PhotoFilter) {
        Haptic.select()
        withAnimation(.easeInOut(duration: 0.2)) { photoFilter = (photoFilter == f && f != .all) ? .all : f }
    }

    private func photoSectionHeader(_ title: String, note: String? = nil, link: String? = nil, action: (() -> Void)? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).buddyFont(18, .semibold).foregroundStyle(Color.verde900)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if let link, let action {
                Button(action: action) {
                    Text(link).buddyFont(14, .semibold).foregroundStyle(Color.verde900).underline()
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
            } else if let note {
                Text(note).buddyFont(13).foregroundStyle(Color.inkMuted)
            }
        }
    }

    private func photoTile(_ url: String, width: CGFloat, height: CGFloat, radius: CGFloat = 16) -> some View {
        Color.arena.frame(width: width, height: height)
            .overlay(CachedImage(urlString: url) { img in img.resizable().scaledToFill() } placeholder: { Color.arena })
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .photoZoomSource(id: url, in: photoZoom, cornerRadius: radius)
    }

    private func placePhotosSection(width w: CGFloat) -> some View {
        let half = (w - 8) / 2
        let rest = Array(ownerUrls.dropFirst())
        return VStack(alignment: .leading, spacing: 12) {
            photoSectionHeader("El negocio", note: "Fotos del negocio")
            if let cover = ownerUrls.first {
                Button { openPhoto(cover) } label: {
                    photoTile(cover, width: w, height: 210)
                        .overlay(alignment: .bottomLeading) {
                            Text("Portada").buddyFont(12, .medium).foregroundStyle(.white)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 10))
                                .padding(12)
                        }
                }
                .buttonStyle(.plain).id(cover)
                .accessibilityLabel("Foto de portada")
            }
            if !rest.isEmpty {
            LazyVGrid(columns: [GridItem(.fixed(half), spacing: 8), GridItem(.fixed(half))], spacing: 8) {
                ForEach(rest, id: \.self) { url in
                    Button { openPhoto(url) } label: { photoTile(url, width: half, height: 140) }
                        .buttonStyle(.plain).id(url)
                        .accessibilityLabel("Foto del negocio")
                }
            }
            }
        }
    }

    private func productPhotosSection(width w: CGFloat) -> some View {
        let side = (w - 16) / 3
        let items = photoFilter == .products ? productPhotos : Array(productPhotos.prefix(6))
        return VStack(alignment: .leading, spacing: 12) {
            photoSectionHeader("Productos", link: "Ver productos") {
                Haptic.select(); userPickedTab = true
                withAnimation(.easeInOut(duration: 0.2)) { tab = .productos }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 8), count: 3), spacing: 8) {
                ForEach(items, id: \.url) { item in
                    Button {
                        let all = allProductPhotos
                        guard !all.isEmpty else { return }
                        productShownId = entryId(item.entry.product, item.entry.pres)
                        presentPhotoViewer { productViewer = ProductPhotoSet(photos: all, productId: item.entry.product.id,
                                                        start: all.firstIndex(of: item.url) ?? 0) }
                    } label: { photoTile(item.url, width: side, height: side, radius: 14) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.entry.product.name)
                }
            }
        }
    }

    /// Foto de un viajero → la página Publicación de su trip, igual que desde
    /// Comunidad o el perfil (Keyla, 2 Dic 2026; estándar de publicaciones).
    /// La galería solo trae el id del trip: se pide antes de abrir. Si falla
    /// (sin señal), se abre la foto como antes para no dejar el toque muerto.
    private func openTravelerTrip(_ photo: GalleryPhoto) {
        Task {
            if let j = try? await APIClient.shared.fetchJourney(id: photo.journeyId) {
                let v = gallery?.visits.first { $0.journeyId == photo.journeyId }
                travelerPost = TripPostRoute(journey: j, photoUrl: photo.url,
                                             authorName: v?.traveler?.fullName, authorAvatar: v?.traveler?.avatarUrl)
            } else {
                openPhoto(photo.url)
            }
        }
    }

    private func travelerPhotosSection(width w: CGFloat) -> some View {
        let half = (w - 8) / 2
        return VStack(alignment: .leading, spacing: 12) {
            photoSectionHeader("De viajeros", note: "Fotos de la comunidad")
            LazyVGrid(columns: [GridItem(.fixed(half), spacing: 8), GridItem(.fixed(half))], alignment: .leading, spacing: 14) {
                ForEach(travelerPhotos) { t in
                    VStack(alignment: .leading, spacing: 6) {
                        Button { openTravelerTrip(t.photo) } label: { photoTile(t.photo.url, width: half, height: 170) }
                            .buttonStyle(.plain).id(t.photo.url)
                            .accessibilityLabel("Foto de \(t.name ?? "un viajero")")
                            .contextMenu {
                                if t.photo.isMine, t.photo.isDeletable {
                                    Button(role: .destructive) { photoPendingDeletion = t.photo } label: {
                                        Label("Eliminar foto", systemImage: "trash")
                                    }
                                }
                            }
                        HStack(spacing: 6) {
                            Text(PlacePublicInfo.initials(t.name ?? "V").prefix(1))
                                .buddyFont(11, .semibold).foregroundStyle(.white)
                                .frame(width: 22, height: 22).background(Color.verde900, in: Circle())
                            Text([t.name, t.date.map { Self.monthYear.string(from: $0) }].compactMap { $0 }.joined(separator: " · "))
                                .buddyFont(12).foregroundStyle(Color.inkMuted).lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private static let monthYear = BuddyFormat.shortMonthYear

    @ViewBuilder
    private var ownerFotosTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isLoadingGallery {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 30)
            } else if allPhotos.isEmpty {
                if canAddPhoto {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            addPhotoTile
                            if let ctx = editCtx { BusinessLocalPhotos(ctx: ctx, onOpen: openPhoto, zoom: photoZoom) }
                        }
                        .padding(.horizontal, 20)
                    }
                } else {
                    emptyState(icon: "photo.on.rectangle.angled", text: "Todavía no hay fotos de este lugar")
                }
            } else if expanded {
                // Pantalla completa: cuadrícula de 3 columnas con TODAS las
                // fotos, sin carrusel lateral (Keyla, 20 Nov 2026).
                ScrollViewReader { proxy in
                // Mismo tamaño de foto abierto y cerrado (Keyla, 23 Nov 2026).
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(cardSide), spacing: 8, alignment: .top), count: 3), alignment: .leading, spacing: 8) {
                    if canAddPhoto {
                        Color.clear.frame(width: cardSide, height: photoRowHeight).overlay(addPhotoTile)
                    }
                    ForEach(ownerUrls, id: \.self) { url in
                        Button { openPhoto(url) } label: {
                            Color.clear.frame(width: cardSide, height: photoRowHeight)
                                .overlay(CachedImage(urlString: url) { img in img.resizable().scaledToFill() }
                                         placeholder: { Rectangle().fill(Color.sandLight) })
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .photoZoomSource(id: url, in: photoZoom, cornerRadius: 10)
                        }
                        .buttonStyle(.plain)
                        .id(url)
                    }
                    ForEach(galleryPhotos.filter { !ownerUrls.contains($0.url) }) { photo in
                        Button {
                            presentPhotoViewer { zoomUrl = photo.url; visorFoto = VisorFotoInicio(indice: allPhotos.firstIndex(of: photo.url) ?? 0) }
                        } label: {
                            Color.clear.frame(width: cardSide, height: photoRowHeight)
                                .overlay(CachedImage(urlString: photo.url) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: { Rectangle().fill(Color.sandLight) })
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .photoZoomSource(id: photo.url, in: photoZoom, cornerRadius: 10)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Foto del lugar")
                        .accessibilityIdentifier("placePhoto")
                        .id(photo.url)
                        .contextMenu {
                            if photo.isMine, photo.isDeletable {
                                Button(role: .destructive) { photoPendingDeletion = photo } label: {
                                    Label("Eliminar foto", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .onChange(of: zoomUrl) { _, url in
                    // La miniatura de la foto que se ve, en pantalla (Keyla, 21 Nov 2026).
                    guard visorFoto != nil, let url else { return }
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { proxy.scrollTo(url, anchor: .center) }
                }
                }
            } else {
                // Sin "Ver todas": tocar cualquier foto abre el visor, y ahí
                // se recorren TODAS (no solo las de esta fila).
                ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        addPhotoTile
                        if let ctx = editCtx { BusinessLocalPhotos(ctx: ctx, side: cardSide, height: photoRowHeight, onOpen: openPhoto, zoom: photoZoom) }
                        else { OwnerPhotosRow(spotId: place.id.uuidString.lowercased(), side: cardSide, height: photoRowHeight, onOpen: openPhoto, zoom: photoZoom) }

                        ForEach(galleryPhotos) { photo in
                            Button {
                                guard !justDragged else { return }
                                presentPhotoViewer { zoomUrl = photo.url; visorFoto = VisorFotoInicio(indice: allPhotos.firstIndex(of: photo.url) ?? 0) }
                            } label: {
                                CachedImage(urlString: photo.url) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: {
                                    Rectangle().fill(Color.sandLight)
                                }
                                .frame(width: cardSide, height: photoRowHeight)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .photoZoomSource(id: photo.url, in: photoZoom, cornerRadius: 10)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Foto del lugar")
                            .accessibilityIdentifier("placePhoto")
                            .id(photo.url)
                            // Solo sobre las propias: el menú de una foto ajena
                            // no tendría ninguna acción que ofrecer. El
                            // long-press y no un botón visible porque borrar es
                            // excepcional y no debe competir con mirar.
                            .contextMenu {
                                if photo.isMine, photo.isDeletable {
                                    Button(role: .destructive) {
                                        photoPendingDeletion = photo
                                    } label: {
                                        Label("Eliminar foto", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .onChange(of: zoomUrl) { _, url in
                    // La miniatura de la foto que se ve, en pantalla (Keyla, 21 Nov 2026).
                    guard visorFoto != nil, let url else { return }
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { proxy.scrollTo(url, anchor: .center) }
                }
                }
            }
        }
        .padding(.top, 20)
        .padding(.bottom, 6)
    }

    // MARK: Info

    private var infoTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Aún no hay horario, precios ni contacto guardados: no se muestran
            // filas "Por confirmar". Si el lugar tiene negocio, la acción es
            // preguntarle, con el mismo estilo de fila (Keyla, 20 Nov 2026).
            // Descripción y horario que el negocio publicó en Mi negocio (Keyla, 26 Nov 2026).
            // El dueño solo ve el editor, no la descripción repetida (Keyla, 26 Nov 2026).
            // Ficha del negocio rediseñada (Keyla, 1 Dic 2026): acciones arriba,
            // «Sobre», horario de la semana con hoy resaltado y la ubicación.
            if editCtx == nil { infoActions.padding(.bottom, 12) }
            PlacePublicInfo(spotId: place.id.uuidString.lowercased(), showsAbout: editCtx == nil,
                            placeName: place.name) {
                if !expanded { onPanelDragEnd?(-100) }
            }
            // Sin sección Ubicación en la ficha (Keyla, 2 Dic 2026): «Cómo llegar» ya está arriba.
            if let ctx = editCtx {
                BusinessPanelAbout(ctx: ctx)
                // Sin "Cobertura" en la ficha del dueño (Keyla, 26 Nov 2026).
            }

            if editCtx == nil { CoverageRow(spotId: place.id.uuidString.lowercased()) }

            if !place.description.isEmpty {
                Text(place.description)
                    .buddyFont(14)
                    .foregroundStyle(.primary)
            }

            if HomeRowsView.showsBuddyTools {
            if place.isCollected {
                Label("Ya desbloqueaste el recuerdo de este lugar", systemImage: "checkmark.circle.fill")
                    .buddyFont(13, .semibold).foregroundStyle(Color.teal)
            } else {
                Label("Aquí desbloqueas un recuerdo", systemImage: "sparkles")
                    .buddyFont(13).foregroundStyle(Color.sand)
            }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Buddies

    @ViewBuilder
    private var buddiesTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            if destinationId == nil {
                emptyState(icon: "person.2", text: "No pudimos ubicar los buddies de este lugar")
            } else if isLoadingBuddies {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 30)
            } else if buddies.isEmpty {
                emptyState(icon: "person.2", text: "Todavía no hay buddies en este destino")
            } else {
                ForEach(Array(buddies.enumerated()), id: \.offset) { i, buddy in
                    if i > 0 { Divider().padding(.leading, 66) }
                    HStack(spacing: 12) {
                        ZStack(alignment: .bottomTrailing) {
                            CachedImage(urlString: buddy.avatarUrl) { img in
                                img.resizable().scaledToFill()
                            } placeholder: {
                                Circle().fill(Color.sandLight)
                                    .overlay(Text(buddy.initial).buddyFont(15, .bold).foregroundStyle(Color.ink))
                            }
                            .frame(width: 40, height: 40)
                            .clipShape(Circle())

                            if buddy.isAvailable == true {
                                Circle().fill(Color.onlineGreen).frame(width: 11, height: 11)
                                    .overlay(Circle().strokeBorder(Color.surface, lineWidth: 2))
                            }
                        }
                        Text(buddy.fullName ?? "Buddy")
                            .buddyFont(14, .semibold)
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                }
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private func emptyState(icon: String, text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .buddyFont(28, .light)
                .foregroundStyle(Color.inkMuted)
            Text(text)
                .buddyFont(13)
                .foregroundStyle(Color.inkMuted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 30)
        .padding(.horizontal, 40)
    }
}

