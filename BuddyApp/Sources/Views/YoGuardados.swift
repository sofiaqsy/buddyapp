import SwiftUI
import CoreLocation

// MARK: - Yo · Guardados (tablero «Yo · Guardados», Keyla 1 Dic 2026)
// Filtros Todo · Lugares · Productos, mapa de guardados, lugares para visitar,
// productos y servicios, y fotos de la comunidad. Todo con piezas de BuddyKit.

@MainActor final class SavedStore: ObservableObject {
    static let shared = SavedStore()
    @Published var places: [APIPlaceCard] = []
    @Published var trips: [APIJourney] = []
    @Published private(set) var loaded = false
    @Published private(set) var failed = false

    var total: Int { places.count + trips.count + SavedProductsStore.shared.items.count }

    func load() async {
        async let t = try? await APIClient.shared.fetchSavedTrips()
        async let p = try? await APIClient.shared.fetchSavedPlaces()
        async let _r: Void = SavedProductsStore.shared.load()
        let (trips, places) = await (t, p)
        _ = await _r
        failed = trips == nil && places == nil
        self.trips = trips ?? []
        // Distancia desde donde estoy (el servidor no la sabe).
        let here = LocationService.current?.stableLocation ?? LocationService.current?.userLocation
        self.places = (places ?? []).map { c in
            var c = c
            if c.distanceMeters == nil, let here, let la = c.lat, let lo = c.lng {
                c.distanceMeters = Int(here.distance(from: CLLocation(latitude: la, longitude: lo)))
            }
            return c
        }
        loaded = true
    }

    func removePlace(_ card: APIPlaceCard) async {
        let before = places
        places.removeAll { $0.id == card.id }
        // La ficha del lugar lee SpotInfoStore: que también muestre «no guardado».
        let wasSaved = SpotInfoStore.shared.info[card.id]?.savedByMe
        SpotInfoStore.shared.info[card.id]?.savedByMe = false
        do { try await APIClient.shared.setSpotSaved(spotId: card.id, saved: false) }
        catch { places = before; if let w = wasSaved { SpotInfoStore.shared.info[card.id]?.savedByMe = w } }
    }
}

struct YoGuardadosSection: View {
    let onOpenTrip: (APIJourney) -> Void
    @ObservedObject private var store = SavedStore.shared
    @ObservedObject private var reactions = TripReactionStore.shared
    @ObservedObject private var products = SavedProductsStore.shared
    @State private var filter = "todo"
    @State private var ask: BusinessChatTarget? = nil
    /// Producto guardado abierto en su detalle (el mismo de Inicio, 2 Dic 2026).
    @State private var openSaved: SavedProduct? = nil

    private var showPlaces: Bool { filter == "todo" || filter == "lugares" }
    private var showProducts: Bool { filter == "todo" || filter == "productos" }
    private var showPosts: Bool { filter == "todo" || filter == "publicaciones" }

    var body: some View {
        Group {
            if !store.loaded {
                ProgressView().tint(Color.brand).frame(maxWidth: .infinity).padding(.top, 24)
            } else if store.places.isEmpty && store.trips.isEmpty && products.items.isEmpty {
                empty
            } else {
                content
            }
        }
        .task { if !store.loaded { await store.load() } }
        // Guardar o quitar desde la Publicación actualiza la lista (Keyla, 3 Dic 2026).
        .onChange(of: reactions.savedVersion) { _, _ in Task { await store.load() } }
        .fullScreenCover(item: $ask) { t in BusinessChatView(target: t) }
        .navigationDestination(item: $openSaved) { p in SavedProductDetailLoader(saved: p) }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 20) {
            ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                FilterPill(title: "Todo", selected: filter == "todo") { filter = "todo" }
                FilterPill(title: "Lugares · \(store.places.count)", selected: filter == "lugares") { filter = "lugares" }
                FilterPill(title: "Productos · \(products.items.count)", selected: filter == "productos") { filter = "productos" }
                // Las publicaciones guardadas también suman en «Guardados · N» (Keyla, 2 Dic 2026).
                if !store.trips.isEmpty {
                    FilterPill(title: "Publicaciones · \(store.trips.count)", selected: filter == "publicaciones") { filter = "publicaciones" }
                }
            }
            .padding(.horizontal, Spacing.edge)
            }

            // Sin mapa en Guardados (Keyla, 1 Dic 2026).

            if showPlaces, !store.places.isEmpty {
                section("PARA VISITAR", "Lugares") {
                    VStack(spacing: 10) {
                        ForEach(store.places, id: \.id) { p in
                            SavedPlaceRow(card: p, onRemove: { Task { await store.removePlace(p) } })
                        }
                    }
                }
            }

            if showProducts, !products.items.isEmpty {
                section("PARA COMPRAR O RESERVAR", "Productos y servicios") {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                        ForEach(products.items) { p in
                            ProductTile(product: p, onAsk: { ask = chatTarget(p) },
                                        onRemove: { Task { await products.toggle(p) } },
                                        onOpen: { if p.spotId != nil { openSaved = p } })
                        }
                    }
                }
            }

            if showPosts, !store.trips.isEmpty {
                section("INSPIRACIÓN", "Fotos de la comunidad") {
                    PhotoGrid3(items: store.trips, onTap: onOpenTrip)
                }
            }
        }
    }

    private func section<C: View>(_ eyebrow: String, _ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(eyebrow).font(.system(size: 11, weight: .bold)).tracking(1.2).foregroundStyle(Color.terracota600)
                Text(title).font(.system(size: 19, weight: .heavy)).foregroundStyle(Color.verde900)
                    .accessibilityAddTraits(.isHeader)
            }
            content()
        }
        .padding(.horizontal, Spacing.edge)
    }

    private func chatTarget(_ p: SavedProduct) -> BusinessChatTarget {
        BusinessChatTarget(spotId: p.spotId, title: p.businessName ?? "Negocio",
                           card: BizCard(kind: "product", title: p.name, price: p.price, imageUrl: p.imageUrl, productId: p.productId))
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "bookmark").font(.system(size: 20, weight: .semibold)).foregroundStyle(Color.verde900)
                .frame(width: 44, height: 44).background(Color.salvia100, in: Circle())
            Text(store.failed ? "No pudimos cargar tus guardados" : "Aún no guardas nada")
                .font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
            Text(store.failed ? "Desliza hacia abajo para intentar de nuevo."
                 : "Toca Guardar en un lugar, un producto o una publicación de Comunidad y aparecerá aquí.")
                .font(.system(size: 13)).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 20).padding(.horizontal, 16)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, Spacing.edge)
    }
}

/// Cuadrícula de 3 columnas con fotos 3:4 (Mis fotos, Guardados).
struct PhotoGrid3: View {
    let items: [APIJourney]
    let onTap: (APIJourney) -> Void

    var body: some View {
        let w = (UIScreen.main.bounds.width - Spacing.edge * 2 - 12) / 3
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(w), spacing: 6), count: 3), alignment: .leading, spacing: 6) {
            ForEach(items) { j in
                Button { onTap(j) } label: {
                    TripCoverImage(urlString: j.pageThumbs?.first ?? j.coverUrl ?? j.destination?.coverUrl,
                                   place: j.destination?.name ?? "", trim: false)
                        .frame(width: w, height: w * 4 / 3)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Foto de \(j.destination?.name ?? j.place?.name ?? "la comunidad")")
            }
        }
    }
}
