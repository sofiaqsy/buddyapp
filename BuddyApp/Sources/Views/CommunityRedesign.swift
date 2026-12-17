import SwiftUI

// MARK: - Comunidad rediseñada (Keyla, 1 Dic 2026)
// Tableros «Comunidad · Inicio» y «Comunidad · Ciudad». Reusa la tarjeta de trip
// (StoryCarouselCard) en dos tamaños, el mismo visor y los mismos me gusta.

/// A quién sigo (migración 046). Cambia al instante y vuelve atrás si falla.
@MainActor final class FollowStore: ObservableObject {
    static let shared = FollowStore()
    @Published private(set) var ids: Set<String> = []
    @Published private(set) var loaded = false
    /// Cuántos me siguen (Yo · Tu perfil). nil si el servidor no lo envía.
    @Published private(set) var followers: Int? = nil

    func load() async {
        guard Session.isVerified else { ids = []; loaded = true; return }
        if let r = try? await APIClient.shared.fetchFollowingAndFollowers() {
            ids = Set(r.ids.map { $0.lowercased() })
            followers = r.followers
        }
        loaded = true
    }

    func isFollowing(_ id: String) -> Bool { ids.contains(id.lowercased()) }

    @discardableResult
    func toggle(_ id: String) async -> Bool {
        let key = id.lowercased()
        let was = ids.contains(key)
        if was { ids.remove(key) } else { ids.insert(key) }
        do { try await APIClient.shared.setFollow(travelerId: key, on: !was); return true }
        catch { if was { ids.insert(key) } else { ids.remove(key) }; return false }
    }
}

/// Filtro de Comunidad: todo, un destino o las personas que sigo.
enum CommunityFilter: Hashable {
    case all, destination(String), following
}

/// Botón Seguir / Siguiendo para el perfil de un viajero.
struct FollowButton: View {
    let travelerId: String
    /// Píldora de 28 pt, como Editar en Yo (perfil de otra persona, 3 Dic 2026).
    var compact = false
    @ObservedObject private var store = FollowStore.shared
    @State private var failed = false

    var body: some View {
        let on = store.isFollowing(travelerId)
        Button {
            Haptic.select()
            Task { failed = !(await store.toggle(travelerId)) }
        } label: {
            Text(failed ? "Sin conexión" : (on ? "Siguiendo" : "Seguir"))
                .font(.system(size: compact ? 13 : 15, weight: compact ? .bold : .semibold))
                .foregroundStyle(on ? Color.verde900 : .white)
                .padding(.horizontal, compact ? 12 : 22).frame(height: compact ? 28 : 40)
                .background(on ? Color.white : Color.verde900, in: Capsule())
                .overlay(Capsule().strokeBorder(on ? Color.border : .clear, lineWidth: 1))
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(on ? "Siguiendo. Toca para dejar de seguir" : "Seguir")
        .task { if !store.loaded { await store.load() } }
    }
}

/// Encabezado de sección del rediseño: antetítulo terracota, título y subtítulo.
struct CommunitySectionHeader<Trailing: View>: View {
    let eyebrow: String
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                // Comunidad ordenada (Keyla, 12 Dic 2026): sin antetítulo, solo título + «Ver todos».
                if !eyebrow.isEmpty {
                    Text(eyebrow).font(.system(size: 11, weight: .bold)).tracking(1.2).foregroundStyle(Color.terracota600)
                }
                Text(title).font(.system(size: 20, weight: .heavy)).foregroundStyle(Color.verde900)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle { Text(subtitle).font(.system(size: 13)).foregroundStyle(Color.inkMuted) }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, Spacing.edge)
    }
}

/// «Ver todos» en píldora, como el diseño.
struct SeeAllPill: View {
    var title: String = "Ver todos"
    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
        }
        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.verde900)
        .padding(.horizontal, 12).frame(height: 34)
        .background(Color.pildora, in: Capsule())
    }
}

/// Tarjeta compacta de un trip (150×190): foto y autor. Abre el mismo visor.
struct CompactTripCard: View {
    let journey: APIJourney
    var width: CGFloat = 150
    var height: CGFloat = 190
    let onOpen: () -> Void

    private var cover: String? { journey.pageThumbs?.first ?? journey.coverUrl ?? journey.destination?.coverUrl }
    private var author: String { (journey.users?.fullName ?? "Viajero").capitalized }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { Haptic.light(); onOpen() } label: {
                TripCoverImage(urlString: cover, place: journey.destination?.name ?? "", trim: false)
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Publicación de \(author)")
            authorRow
        }
        .frame(width: width, alignment: .leading)
    }

    @ViewBuilder private var authorRow: some View {
        let row = HStack(spacing: 6) {
            Circle().fill(Color.terracotta).frame(width: 22, height: 22)
                .overlay {
                    CachedImage(urlString: journey.users?.avatarUrl) { img in
                        img.resizable().scaledToFill().frame(width: 22, height: 22).clipShape(Circle())
                    } placeholder: {
                        Text(String(author.prefix(1))).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    }
                }
            Text(author).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.verde900).lineLimit(1)
        }
        // Zona de toque de 44 pt sin mover el diseño: 11 pt arriba y abajo que no
        // ocupan lugar (Keyla, 3 Dic 2026: el nombre de 22 pt era fácil de errar).
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .padding(.vertical, -11)
        if let id = journey.users?.id {
            NavigationLink(value: TravelerProfileRoute(travelerId: id, name: journey.users?.fullName,
                                                       avatarUrl: journey.users?.avatarUrl)) { row }
                .buttonStyle(.plain)
                .accessibilityHint("Abre el perfil")
        } else {
            row
        }
    }
}

/// «Hace 2 días» para la tarjeta grande de Recientes.
enum RelativeAgo {
    static func text(_ date: Date?) -> String? {
        guard let date else { return nil }
        let days = Calendar.current.dateComponents([.day], from: date, to: Date()).day ?? 0
        switch days {
        case ..<1: return "Hoy"
        case 1: return "Ayer"
        case 2..<7: return "Hace \(days) días"
        case 7..<14: return "Hace 1 semana"
        case 14..<31: return "Hace \(days / 7) semanas"
        default:
            return BuddyFormat.dayMonthYear.string(from: date)
        }
    }
}

// MARK: - Comunidad · Ciudad

struct CommunityCityRoute: Hashable {
    let name: String
    let journeys: [APIJourney]
}

struct CommunityCityView: View {
    let route: CommunityCityRoute
    @Environment(\.dismiss) private var dismiss
    @State private var presented: StoriesRowsView.Presented? = nil

    private var cover: String? { route.journeys.lazy.compactMap { $0.pageThumbs?.first ?? $0.coverUrl }.first }
    private var photoCount: Int { route.journeys.reduce(0) { $0 + max(1, $1.pageThumbs?.count ?? 1) } }
    /// Lugares que los viajeros etiquetaron en estos trips, sin repetir.
    private var tagged: [String] {
        var seen = Set<String>(); var out: [String] = []
        for j in route.journeys {
            for n in (j.spotNames ?? []) + [j.spot?.name].compactMap({ $0 })
            where !n.isEmpty && seen.insert(n.lowercased()).inserted { out.append(n) }
        }
        return out
    }

    var body: some View {
        let half = (UIScreen.main.bounds.width - Spacing.edge * 2 - 12) / 2
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    Color.arena.frame(height: 260)
                        .overlay(CachedImage(urlString: cover) { img in img.resizable().scaledToFill() } placeholder: { Color.arena })
                        .clipped()
                    LinearGradient(stops: [.init(color: .black.opacity(0.25), location: 0),
                                           .init(color: .clear, location: 0.4),
                                           .init(color: .black.opacity(0.55), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(route.name).font(.system(size: 32, weight: .heavy)).foregroundStyle(.white)
                            .accessibilityAddTraits(.isHeader)
                        Text(photoCount == 1 ? "1 foto" : "\(photoCount) fotos")
                            .font(.system(size: 15)).foregroundStyle(.white.opacity(0.9))
                    }
                    .padding(.horizontal, Spacing.edge).padding(.bottom, 18)
                }
                .frame(height: 260)
                .overlay(alignment: .topLeading) {
                    Button { Haptic.light(); dismiss() } label: {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color.verde900).frame(width: 44, height: 44)
                            .background(Color.white, in: Circle()).backHitArea()
                    }
                    .buttonStyle(.pressable)
                    .accessibilityLabel("Volver a Comunidad")
                    .padding(.leading, 16).padding(.top, 60)
                }

                if !tagged.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Lugares etiquetados").font(.system(size: 18, weight: .heavy)).foregroundStyle(Color.verde900)
                            Spacer()
                            Text("Por los viajeros").font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                        }
                        .padding(.horizontal, Spacing.edge)
                        ScrollView(.horizontal) {
                            HStack(spacing: 10) {
                                ForEach(tagged, id: \.self) { name in
                                    HStack(spacing: 10) {
                                        BuddyIcon(name: .distancia, size: 18, duotone: false)
                                            .frame(width: 40, height: 40)
                                            .overlay(Circle().strokeBorder(Color.terracotta, lineWidth: 2))
                                        Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.verde900)
                                    }
                                    .padding(.leading, 10).padding(.trailing, 14).padding(.vertical, 10)
                                    .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                                }
                            }
                            .padding(.horizontal, Spacing.edge)
                        }
                        .scrollIndicators(.hidden)
                    }
                    .padding(.top, 24)
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Fotos compartidas").font(.system(size: 18, weight: .heavy)).foregroundStyle(Color.verde900)
                    LazyVGrid(columns: [GridItem(.fixed(half), spacing: 12), GridItem(.fixed(half))], alignment: .leading, spacing: 16) {
                        ForEach(route.journeys) { j in
                            CompactTripCard(journey: j, width: half, height: 220) {
                                presented = .init(row: "city", list: route.journeys, start: j)
                            }
                        }
                    }
                }
                .padding(.horizontal, Spacing.edge)
                .padding(.top, 26)
                .padding(.bottom, 130)
            }
        }
        .tracksScreen(.city)
        .scrollIndicators(.hidden)
        .ignoresSafeArea(edges: .top)
        .background(Color.hueso.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        // Estándar de publicaciones (Keyla, 1 Dic 2026): todo trip abre Publicación.
        .navigationDestination(item: Binding(
            get: { presented.map { TripPostRoute(journey: $0.start) } },
            set: { if $0 == nil { presented = nil } })) { r in
            TripCommentsView(journey: r.journey, post: true)
        }
    }
}

/// Chip del rediseño de Comunidad: blanco sin borde, 36 de alto.
struct CommunityChip: View {
    let title: String
    var selected = false
    var pin = false
    let action: () -> Void
    var body: some View { FilterPill(title: title, selected: selected, height: 36, pin: pin, action: action) }
}

/// Comunidad · un solo feed (13 Dic 2026): dos columnas con alturas distintas,
/// como Pinterest. Cada foto lleva su ciudad (salvo con filtro de ciudad),
/// autor y me gusta.
struct CommunityMasonry: View {
    let items: [APIJourney]
    var showsCity = true
    let onOpen: (APIJourney) -> Void

    /// Alturas que se alternan para que las columnas no queden parejas.
    private static let ratios: [CGFloat] = [4.0/3.0, 1, 5.0/4.0, 1, 4.0/3.0, 5.0/4.0]

    /// Ancho de cada una de las dos columnas.
    static var columnWidth: CGFloat { (UIScreen.main.bounds.width - Spacing.edge * 2 - 12) / 2 }

    /// Reparte al más corto, como una columna CSS. El esqueleto usa el mismo reparto.
    static func columns<T>(_ items: [T], width: CGFloat) -> (left: [(T, CGFloat)], right: [(T, CGFloat)]) {
        var left: [(T, CGFloat)] = [], right: [(T, CGFloat)] = []
        var lh: CGFloat = 0, rh: CGFloat = 0
        for (i, j) in items.enumerated() {
            let h = width * ratios[i % ratios.count]
            if lh <= rh { left.append((j, h)); lh += h + 50 } else { right.append((j, h)); rh += h + 50 }
        }
        return (left, right)
    }

    var body: some View {
        let width = Self.columnWidth
        let (left, right) = Self.columns(items, width: width)
        return HStack(alignment: .top, spacing: 12) {
            column(left, width: width)
            column(right, width: width)
        }
        .padding(.horizontal, Spacing.edge)
    }

    private func column(_ list: [(APIJourney, CGFloat)], width: CGFloat) -> some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(list, id: \.0.id) { j, h in
                MasonryTile(journey: j, width: width, height: h, showsCity: showsCity) { onOpen(j) }
            }
        }
        .frame(width: width)
    }
}

private struct MasonryTile: View {
    let journey: APIJourney
    let width: CGFloat
    let height: CGFloat
    let showsCity: Bool
    let onOpen: () -> Void

    private var cover: String? { journey.pageThumbs?.first ?? journey.coverUrl ?? journey.destination?.coverUrl }
    private var city: String { journey.destination?.name ?? journey.place?.name ?? "" }
    private var author: String { (journey.users?.fullName ?? "Viajero").capitalized }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Foto limpia, sin etiqueta encima (tablero refinado, 13 Dic 2026).
            Button { Haptic.light(); onOpen() } label: {
                TripCoverImage(urlString: cover, place: city, trim: false)
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Publicación de \(author)\(city.isEmpty ? "" : " en \(city)")")
            HStack(spacing: 7) {
                authorBlock
                if let n = journey.likesCount, n > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "heart").font(.system(size: 11, weight: .semibold))
                        Text("\(n)").font(.system(size: 12))
                    }
                    .foregroundStyle(Color.inkMuted)
                    .accessibilityLabel("\(n) me gusta")
                }
            }
            .padding(.horizontal, 2)
        }
    }

    /// Autor y, debajo en gris con un pin pequeño, la ciudad. Abre el perfil.
    @ViewBuilder private var authorBlock: some View {
        let row = HStack(spacing: 7) {
            Circle().fill(Color.terracotta).frame(width: 26, height: 26)
                .overlay {
                    CachedImage(urlString: journey.users?.avatarUrl) { img in
                        img.resizable().scaledToFill().frame(width: 26, height: 26).clipShape(Circle())
                    } placeholder: {
                        Text(String(author.prefix(1))).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(author).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.verde900).lineLimit(1)
                if showsCity && !city.isEmpty {
                    HStack(spacing: 3) {
                        LocationPin(size: 9, color: Color.inkMuted)
                        Text(city).font(.system(size: 11.5)).foregroundStyle(Color.inkMuted).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        if let id = journey.users?.id {
            NavigationLink(value: TravelerProfileRoute(travelerId: id, name: journey.users?.fullName,
                                                       avatarUrl: journey.users?.avatarUrl)) { row }
                .buttonStyle(.plain)
                .accessibilityHint("Abre el perfil")
        } else {
            row
        }
    }
}
