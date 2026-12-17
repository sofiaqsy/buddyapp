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
    let onOpenSearch: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var filter: String?
    @State private var showsMap = false
    @State private var camera: MapCameraPosition = .automatic
    @State private var selectedId: String?

    init(route: ListadoRoute, places: [APIPlaceCard], onOpenPlace: @escaping (APIPlaceCard) -> Void,
         onOpenSearch: @escaping () -> Void) {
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
    private var shown: [APIPlaceCard] {
        guard let filter else { return places }
        return places.filter { $0.category == filter }
    }
    private var countLabel: String {
        let n = shown.count
        return n == 1 ? "1 lugar" : "\(n) lugares"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            chips.padding(.top, 14)
            HStack {
                Text(countLabel).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.verde900)
                Spacer()
                viewToggle
            }
            .padding(.horizontal, Spacing.edge)
            .padding(.vertical, 12)
            if showsMap { mapView } else { list }
        }
        .tracksScreen(.list)
        .background(Color.hueso.ignoresSafeArea())
        // Deslizar a la derecha desde el borde vuelve atrás, como el resto (Keyla, 4 Dic 2026).
        .edgeSwipeBack { dismiss() }
    }

    // MARK: encabezado
    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                // Botón atrás estándar de la app (CircleBackButton, Keyla, 2 Dic 2026).
                CircleBackButton { dismiss() }
                VStack(alignment: .leading, spacing: 0) {
                    Text(route.eyebrow.uppercased())
                        .font(.system(size: 11, weight: .bold)).tracking(1.1)
                        .foregroundStyle(Color.terracota600)
                    // El título sigue al filtro: «Todos» desde una categoría no deja el nombre viejo.
                    Text(filter ?? (route.category != nil ? "Lugares" : route.title))
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(Color.verde900)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer()
                Button(action: onOpenSearch) {
                    BuddyIcon(name: .buscar, size: 20, color: .white, duotone: false)
                        .frame(width: 48, height: 48)
                        .background(Color.verde900, in: Circle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Buscar")
            }
            if let subtitle = route.subtitle {
                Text(subtitle).font(.system(size: 14)).foregroundStyle(Color.inkMuted)
                    .padding(.leading, 6)
            }
        }
        .padding(.horizontal, Spacing.edge - 6)
        .padding(.top, 8)
    }

    // MARK: chips
    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                FilterChip(title: "Todos", selected: filter == nil) {
                    Haptic.select(); filter = nil; selectedId = nil; camera = .automatic
                }
                ForEach(categories, id: \.self) { c in
                    FilterChip(title: c, category: c, selected: filter == c) {
                        Haptic.select(); filter = filter == c ? nil : c; selectedId = nil; camera = .automatic
                    }
                }
            }
            .padding(.horizontal, Spacing.edge)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: Lista / Mapa
    private var viewToggle: some View {
        HStack(spacing: 0) {
            toggleButton("Lista", icon: "list.bullet", on: !showsMap) { showsMap = false }
            toggleButton("Mapa", icon: "map", on: showsMap) { showsMap = true }
        }
        .padding(4)
        .background(Color.white, in: Capsule())
    }
    private func toggleButton(_ title: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptic.select(); withAnimation(.easeInOut(duration: 0.2)) { action() } } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                Text(title).font(.system(size: 14, weight: .semibold))
                    .lineLimit(1).fixedSize()   // «Mapa» se partía en dos líneas
            }
            .foregroundStyle(on ? Color.white : Color.verde900)
            .padding(.horizontal, 14).frame(height: 36)
            .background(on ? Color.verde900 : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                ForEach(shown) { card in
                    Button { open(card) } label: { ListadoCard(card: card) }
                        .buttonStyle(.pressable)
                }
            }
            .padding(.horizontal, Spacing.edge)
            .padding(.top, 4)
            .padding(.bottom, 40)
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
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onOpenPlace(card) }
    }
}

/// Tarjeta del listado: foto ancha con la distancia, nombre y categoría debajo.
struct ListadoCard: View {
    let card: APIPlaceCard

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.arena
                .frame(height: 170)
                .overlay {
                    CachedImage(urlString: card.coverUrl) { img in img.resizable().scaledToFill() }
                        placeholder: { Color.arena }
                }
                .clipShape(RoundedRectangle(cornerRadius: 22))
                .overlay(alignment: .topLeading) {
                    if card.delivers == true {
                        Text("A domicilio")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 10).frame(height: 26)
                            .background(Color.verde900, in: Capsule()).padding(12)
                    } else if let d = HomePlaceCard.realDistance(card)?.replacingOccurrences(of: "A ", with: "") {
                        DistanceTag(text: d).padding(12)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(card.name)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color.verde900)
                    .lineLimit(1)
                if let cat = card.category, !cat.isEmpty { CategoryTag(category: cat) }
            }
            .padding(.horizontal, 4)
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
