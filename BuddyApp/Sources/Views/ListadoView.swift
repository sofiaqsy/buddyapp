import SwiftUI
import MapKit

// MARK: - Listado con filtros (Keyla, 1 Dic 2026)
// Tablero «Listado con filtros» del rediseño. Una sola pantalla para todo lo
// que lista lugares: «Ver todos», los accesos por categoría de Inicio y las
// categorías elegidas en Buscar. Chips por categoría, Lista o Mapa.

struct ListadoRoute: Identifiable {
    let id = UUID()
    var eyebrow = "Visita"
    let title: String
    var subtitle: String? = nil
    /// Categoría elegida al abrir (nil = «Todos»).
    var category: String? = nil
}

struct ListadoView: View {
    let route: ListadoRoute
    /// Todos los lugares de la zona (turísticos y negocios).
    let places: [APIPlaceCard]
    let onOpenPlace: (APIPlaceCard) -> Void
    /// Abre Buscar; recibe la categoría puesta (nil = toda la zona).
    let onOpenSearch: (String?) -> Void

    @Environment(\.dismiss) private var systemDismiss
    @Environment(\.slideDismiss) private var slideDismiss
    private func dismiss() { if let slideDismiss { slideDismiss() } else { systemDismiss() } }
    @State private var filter: String?
    @State private var showsMap = false
    @State private var camera: MapCameraPosition = .automatic
    @State private var selectedId: String?
    @State private var nearestFirst = true
    /// Abre los lugares encima en vez de cerrarse antes (cuando vive dentro de Buscar).
    let opensOnTop: Bool
    /// Para contar desde dónde se abrió un lugar: Inicio, o Buscar si la lista se abrió desde ahí.
    var source: TelemetryEvent.Source = .inicio
    @State private var placeOnTop: APIPlaceCard?

    init(route: ListadoRoute, places: [APIPlaceCard], onOpenPlace: @escaping (APIPlaceCard) -> Void,
         onOpenSearch: @escaping (String?) -> Void, opensOnTop: Bool = false, source: TelemetryEvent.Source = .inicio) {
        self.source = source
        self.opensOnTop = opensOnTop
        self.route = route
        self.places = places
        self.onOpenPlace = onOpenPlace
        self.onOpenSearch = onOpenSearch
        _filter = State(initialValue: route.category)
    }

    /// Categorías presentes, en el orden en que aparecen.
    private var categories: [String] {
        var seen = Set<String>(); var out: [String] = []
        for p in places { if let c = p.category, !c.isEmpty, seen.insert(c).inserted { out.append(c) } }
        // La categoría con la que se abrió va primero: se ve qué filtro está puesto.
        if let first = route.category, let i = out.firstIndex(of: first) { out.insert(out.remove(at: i), at: 0) }
        return out
    }
    private static func meters(_ c: APIPlaceCard) -> Double {
        guard let u = LocationService.current?.userLocation, let la = c.lat, let lo = c.lng else { return .greatestFiniteMagnitude }
        return u.distance(from: CLLocation(latitude: la, longitude: lo))
    }
    private func sorted(_ list: [APIPlaceCard]) -> [APIPlaceCard] {
        nearestFirst ? list.sorted { Self.meters($0) < Self.meters($1) }
                     : list.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }
    private var shown: [APIPlaceCard] {
        sorted(filter.map { f in places.filter { $0.category == f } } ?? places)
    }
    /// Reparte los resultados en dos columnas, cada uno en la más baja.
    private var columns: [[(card: APIPlaceCard, ratio: CGFloat)]] {
        let ratios: [CGFloat] = [3/4, 4/5, 1, 1, 4/5, 3/4]
        var cols: [[(card: APIPlaceCard, ratio: CGFloat)]] = [[], []]
        var h: [CGFloat] = [0, 0]
        for (i, card) in shown.enumerated() {
            let r = ratios[i % ratios.count]
            // Casi iguales: a la izquierda, así el siguiente sale bajo el primero y
            // no queda solo a la derecha (Keyla, 14 Dic 2026).
            let c = h[0] <= h[1] + 0.3 ? 0 : 1
            cols[c].append((card, r)); h[c] += 1 / r + 0.25
        }
        return cols
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            chips.padding(.top, 20)
            HStack {
                sortMenu
                Spacer()
                viewToggle
            }
            .padding(.horizontal, Spacing.edge)
            .padding(.top, 18).padding(.bottom, 14)
            if showsMap { mapView } else { list }
        }
        .tracksScreen(.list)
        .background(Color.hueso.ignoresSafeArea())
        .slideCover(item: $placeOnTop) { PlaceCoverScreen(card: $0, source: source) }
        // Las fichas de lo que se ve, cargadas de antemano: al tocar un lugar se abre
        // al instante, también la primera vez (Keyla, 13 Dic 2026).
        .task(id: shown.prefix(8).map(\.id).joined(separator: ",")) {
            for c in shown.prefix(8) {
                if Task.isCancelled { return }
                if HomeRowsView.touristCategories.contains(HomeRowsView.categoryName(c)) {
                    await TouristPlaceView.prefetch(c)
                } else {
                    await BusinessPageView.prefetch(c)
                }
            }
        }
        // Deslizar a la derecha desde el borde: lo hace slideCover (la pantalla sigue al dedo).
    }

    // MARK: encabezado (diseño «Buscador rediseñado», 13 Dic 2026)
    private var title: String { filter ?? (route.category != nil ? "Lugares" : route.title) }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                CircleBackButton { dismiss() }
                    .foregroundStyle(Color.tituloVerde)
                    .background(Color.white, in: Circle())
                    .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 28, weight: .heavy)).tracking(-0.7)
                        .foregroundStyle(Color.tituloVerde)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .accessibilityAddTraits(.isHeader)
                    Text("en Villa Rica").font(.system(size: 13.5)).foregroundStyle(Color.inkMuted)
                }
                Spacer(minLength: 0)
            }
            // La misma barra de Inicio: toca y abre Buscar dentro de esta categoría.
            Button { onOpenSearch(filter) } label: {
                HStack(spacing: 10) {
                    Text("Buscar en \(filter.map { $0.lowercased() } ?? "Villa Rica")")
                        .font(.system(size: 15)).foregroundStyle(Color.inkMuted)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    BuddyIcon(name: .buscar, size: 18, color: .white, duotone: false)
                        .frame(width: 42, height: 42)
                        .background(Color.verde700, in: Circle())
                }
                .padding(.leading, 20).padding(.trailing, 5)
                .frame(height: 52)
                .background(Color.white, in: Capsule())
                .shadow(color: .black.opacity(0.05), radius: 5, y: 2)
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Buscar")
        }
        .padding(.horizontal, Spacing.edge)
        .padding(.top, 8)
    }

    // MARK: categorías con ícono; la elegida en verde
    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 4) {
                categoryTile("Todos", category: nil, selected: filter == nil) {
                    filter = nil
                }
                ForEach(categories, id: \.self) { c in
                    categoryTile(c, category: c, selected: filter == c) {
                        filter = filter == c ? nil : c
                    }
                }
            }
            .padding(.leading, Spacing.edge - 6).padding(.trailing, Spacing.edge)
        }
        .scrollIndicators(.hidden)
    }
    private func categoryTile(_ name: String, category: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptic.select(); action(); selectedId = nil; camera = .automatic
        } label: {
            VStack(spacing: 7) {
                Group {
                    if let category {
                        CategoryGlyph(category: category, size: 24, color: selected ? .white : .verde900,
                                      seedColor: selected ? .terracota300 : .terracotta, duotone: !selected)
                    } else {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(selected ? Color.white : Color.verde900)
                    }
                }
                .frame(width: 56, height: 56)
                .background(selected ? Color.verde700 : Color.white, in: RoundedRectangle(cornerRadius: 18))
                .shadow(color: .black.opacity(0.04), radius: 4, y: 2)
                Text(name)
                    .font(.system(size: 12, weight: selected ? .heavy : .semibold))
                    .foregroundStyle(selected ? Color.tituloVerde : Color.verde900)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(width: 74)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: orden y Lista / Mapa
    private var sortMenu: some View {
        Menu {
            Button("Más cerca primero") { nearestFirst = true }
            Button("De la A a la Z") { nearestFirst = false }
        } label: {
            HStack(spacing: 4) {
                Text(nearestFirst ? "Más cerca primero" : "De la A a la Z")
                    .font(.system(size: 14, weight: .bold))
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(Color.verde900)
            .frame(minHeight: 40)
        }
    }
    private var viewToggle: some View {
        HStack(spacing: 0) {
            toggleButton("Lista", icon: "list.bullet", on: !showsMap) { showsMap = false }
            toggleButton("Mapa", icon: "map", on: showsMap) { showsMap = true }
        }
        .padding(3)
        .background(Color(hex: "E2E6E3"), in: Capsule())
    }
    private func toggleButton(_ title: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptic.select(); withAnimation(.easeInOut(duration: 0.2)) { action() } } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                Text(title).font(.system(size: 13, weight: on ? .bold : .semibold))
                    .lineLimit(1).fixedSize()   // «Mapa» se partía en dos líneas
            }
            .foregroundStyle(on ? Color.tituloVerde : Color.inkMuted)
            .padding(.horizontal, 13).frame(height: 34)
            .background(on ? Color.white : Color.clear, in: Capsule())
            .shadow(color: .black.opacity(on ? 0.06 : 0), radius: 2, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private var list: some View {
        ScrollView {
            // Resultados como «Descubre un poco más» de Inicio: dos columnas de alturas
            // distintas (Keyla, 13 Dic 2026).
            HStack(alignment: .top, spacing: 12) {
                ForEach(0..<2, id: \.self) { c in
                    LazyVStack(spacing: 16) {
                        ForEach(columns[c], id: \.card.id) { e in
                            Button { open(e.card) } label: {
                                DiscoverFeedTile(item: .place(e.card, tourist: false), ratio: e.ratio)
                            }
                            .buttonStyle(.pressable)
                        }
                    }
                }
            }
            .padding(.horizontal, Spacing.edge)
            .padding(.top, 4)
            .padding(.bottom, 120)
        }
        .scrollIndicators(.hidden)
    }

    private var mapView: some View {
        BuddyMap(
            camera: $camera,
            pins: shown.compactMap { card in
                guard let la = card.lat, let lo = card.lng else { return nil }
                return BuddyMapPin(id: card.id, coordinate: CLLocationCoordinate2D(latitude: la, longitude: lo),
                                   accessibilityLabel: card.name, anchor: .bottom) { selected in
                    BuddyDropPin(symbol: CategoryIcon.symbol(for: card.category ?? ""), selected: selected, label: card.name)
                }
            },
            selectedId: selectedId,
            onTapPin: { id in
                Haptic.select()
                selectedId = selectedId == id ? nil : id
            },
            onTapEmpty: { selectedId = nil }
        )
        .overlay(alignment: .bottom) {
            if let id = selectedId, let card = shown.first(where: { $0.id == id }) {
                Button { open(card) } label: { BusinessRow(card: card).background(Color.white, in: RoundedRectangle(cornerRadius: 18)) }
                    .buttonStyle(.pressable)
                    .padding(Spacing.edge)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
        .ignoresSafeArea(edges: .bottom)
    }

    /// Cierra el listado y abre el lugar en su panel.
    private func open(_ card: APIPlaceCard) {
        // Desde Buscar el lugar entra encima, sin cerrar esta lista.
        if opensOnTop { presentSlide { placeOnTop = card }; return }
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onOpenPlace(card) }
    }
}

/// Tarjeta del listado: foto ancha con la distancia, nombre y categoría debajo.
struct ListadoCard: View {
    let card: APIPlaceCard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.arena
                .frame(height: 228)
                .overlay {
                    CachedImage(urlString: card.coverUrl) { img in img.resizable().scaledToFill() }
                        placeholder: { Color.arena }
                }
                .clipShape(RoundedRectangle(cornerRadius: 24))
                // Como en Negocios de Inicio: la distancia sobre la foto, abajo a la izquierda.
                .overlay(alignment: .bottomLeading) {
                    if card.delivers == true {
                        Text("A domicilio")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 10).frame(height: 28)
                            .background(Color.verde900, in: Capsule()).padding(12)
                    } else if let d = HomePlaceCard.realDistance(card)?.replacingOccurrences(of: "A ", with: "") {
                        DistanceTag(text: d).padding(12)
                    }
                }
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(readableBusinessName(card.name))
                        .font(.system(size: 18, weight: .heavy)).tracking(-0.3)
                        .foregroundStyle(Color.verde900)
                        .lineLimit(1)
                    if let cat = card.category, !cat.isEmpty {
                        HStack(spacing: 6) {
                            CategoryGlyph(category: cat, size: 14, color: .inkMuted, seedColor: .terracotta, duotone: false)
                            Text(cat).font(.system(size: 13)).foregroundStyle(Color.inkMuted).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    Text("Ver detalles").font(.system(size: 14, weight: .bold))
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold))
                }
                .foregroundStyle(Color.verde700)
            }
            .padding(.horizontal, 4).padding(.top, 12)
        }
    }
}

/// El mapa del listado con UN lugar ya elegido: pin naranja con nombre y su tarjeta abajo.
/// Lo abre el mapa pequeño de «Cómo llegar» en la ficha (Keyla, 3 Dic 2026).
struct PlaceFocusMapScreen: View {
    let card: APIPlaceCard
    let onOpenPage: () -> Void
    @State private var camera: MapCameraPosition
    @State private var selectedId: String?

    init(card: APIPlaceCard, onOpenPage: @escaping () -> Void) {
        self.card = card
        self.onOpenPage = onOpenPage
        let c = CLLocationCoordinate2D(latitude: card.lat ?? 0, longitude: card.lng ?? 0)
        _camera = State(initialValue: .region(MKCoordinateRegion(center: c, latitudinalMeters: 900, longitudinalMeters: 900)))
        _selectedId = State(initialValue: card.id)
    }

    var body: some View {
        BuddyMap(
            camera: $camera,
            pins: [BuddyMapPin(id: card.id, coordinate: CLLocationCoordinate2D(latitude: card.lat ?? 0, longitude: card.lng ?? 0),
                               accessibilityLabel: card.name, anchor: .bottom) { selected in
                BuddyDropPin(symbol: CategoryIcon.symbol(for: card.category ?? ""), selected: selected, label: card.name)
            }],
            selectedId: selectedId,
            onTapPin: { id in Haptic.select(); selectedId = selectedId == id ? nil : id },
            onTapEmpty: { selectedId = nil }
        )
        .ignoresSafeArea()
        .overlay(alignment: .topLeading) {
            CircleBackButton(action: onOpenPage)
                .background(Color.white, in: Circle())
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                .padding(.leading, Spacing.edge).padding(.top, 8)
        }
        .overlay(alignment: .bottom) {
            if selectedId != nil {
                Button(action: onOpenPage) { BusinessRow(card: card).background(Color.white, in: RoundedRectangle(cornerRadius: 18)) }
                    .buttonStyle(.pressable)
                    .padding(Spacing.edge)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: selectedId)
    }
}
