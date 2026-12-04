import SwiftUI
import CoreLocation

// MARK: - Inicio rediseñado (Keyla, 1 Dic 2026)
// Piezas del tablero «Home rediseñada» de «Buddy — Rediseño de interfaz».
// Reutilizan los datos de siempre (APIPlaceCard, LocalProductTile) y los
// componentes compartidos (BuddyIcon, DistanceTag, CategoryTag, FilterChip).

private func plainDistance(_ card: APIPlaceCard) -> String? {
    HomePlaceCard.realDistance(card)?.replacingOccurrences(of: "A ", with: "")
}

/// Una opción del selector «Tu destino» (Keyla, 2 Dic 2026).
struct HomeDestinationOption: Identifiable {
    let id: String
    let title: String
    let selected: Bool
    let select: () -> Void
}

/// Destino elegido en Inicio: Villa Rica por defecto, o la ciudad donde está el usuario.
@MainActor final class HomeOriginChoice: ObservableObject {
    static let shared = HomeOriginChoice()
    @Published var useMyCity = false
}

/// Encabezado verde: logo, píldora de ubicación, «Tu destino», nombre, frase y buscador.
struct HomeHeader<Search: View>: View {
    let topInset: CGFloat
    let placeName: String
    let slogan: String?
    let locationLabel: String
    let onTapLocation: () -> Void
    /// Opciones del selector de destino (Villa Rica + la ciudad del usuario). Vacío: botón simple.
    var destinationOptions: [HomeDestinationOption] = []
    @ViewBuilder let search: () -> Search

    private var locationPill: some View {
        HStack(spacing: 6) {
            BuddyIcon(name: .distancia, size: 15, color: .terracota300, duotone: false)
            Text(locationLabel).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
        }
        .foregroundStyle(Color.salvia100)
        .padding(.horizontal, 11)
        .frame(height: 34)
        .background(Color.white.opacity(0.06), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image("BuddyLogoWhite").resizable().scaledToFit().frame(height: 28)
                    .accessibilityLabel("Buddy")
                Spacer()
                if destinationOptions.isEmpty {
                    Button(action: onTapLocation) { locationPill }
                        .buttonStyle(.pressable)
                        .accessibilityLabel(locationLabel)
                        .accessibilityHint("Ubicación")
                } else {
                    Menu {
                        ForEach(destinationOptions) { o in
                            Button { Haptic.select(); o.select() } label: {
                                if o.selected { Label(o.title, systemImage: "checkmark") } else { Text(o.title) }
                            }
                        }
                    } label: { locationPill }
                    .accessibilityLabel(locationLabel)
                    .accessibilityHint("Elige tu destino")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("TU DESTINO")
                    .font(.system(size: 12, weight: .bold)).tracking(1.4)
                    .foregroundStyle(Color.terracota300)
                Text(placeName)
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                if let slogan, !slogan.isEmpty {
                    Text(slogan)
                        .font(.system(size: 15))
                        .foregroundStyle(Color.verde300)
                        .lineLimit(2)
                }
            }
            .padding(.top, 26)
            search().padding(.top, 20)
        }
        .padding(.horizontal, Spacing.edge)
        .padding(.top, topInset + 8)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.verde900, in: UnevenRoundedRectangle(bottomLeadingRadius: 28, bottomTrailingRadius: 28))
        // Al tirar hacia abajo, arriba sigue el verde del encabezado (Keyla, 2 Dic 2026).
        .background(alignment: .top) {
            Color.verde900.frame(height: 1000).offset(y: -999).allowsHitTesting(false)
        }
    }
}

/// Encabezado de sección: antetítulo terracota, título, frase y «Ver todos».
struct HomeSectionHeader: View {
    let eyebrow: String
    let title: String
    var subtitle: String? = nil
    var onDark = false
    var onSeeAll: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(eyebrow.uppercased())
                    .font(.system(size: 11, weight: .bold)).tracking(1.1)
                    .foregroundStyle(onDark ? Color.terracota300 : Color.terracota600)
                Text(title)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(onDark ? .white : Color.verde900)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(onDark ? Color.verde300 : Color.inkMuted)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if let onSeeAll {
                Button(action: onSeeAll) {
                    HStack(spacing: 4) {
                        Text("Ver todos")
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(onDark ? .white : Color.verde900)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background(onDark ? Color.verde700 : Color.salvia100, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Ver todos: \(title)")
            }
        }
        .padding(.horizontal, Spacing.edge)
    }
}

/// Fila de accesos por categoría (Miradores, Cataratas, Fincas…): solo las que tienen lugares.
struct CategoryShortcutRow: View {
    /// (nombre real de la categoría, ícono)
    let items: [(name: String, icon: BuddyIconName)]
    let onTap: (String) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(items, id: \.name) { item in
                    Button { onTap(item.name) } label: {
                        VStack(spacing: 8) {
                            BuddyIcon(name: item.icon, size: 26)
                                .frame(width: 58, height: 58)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                                .shadow(color: Color.verde900.opacity(0.06), radius: 4, y: 1)
                            Text(item.name)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.verde900)
                                .lineLimit(1)
                        }
                        .frame(width: 74)
                    }
                    .buttonStyle(.pressable)
                }
            }
            .padding(.horizontal, Spacing.edge)
        }
        .scrollIndicators(.hidden)
    }
}

/// Tarjeta grande de lugar turístico: foto 280 × 196, distancia encima, nombre y categoría debajo.
struct TouristCard: View {
    let card: APIPlaceCard
    /// Negocio con «Lugar turístico»: se muestra su tipo (Mirador) en vez de su categoría (Fincas).
    var touristKind: String? = nil
    @ObservedObject private var ownerStore = OwnerPhotoStore.shared
    /// Negocio con «Lugar turístico»: su portada del dueño, no la foto vieja del lugar (Keyla, 3 Dic 2026).
    private var isBusiness: Bool { !HomeRowsView.touristCategories.contains(HomeRowsView.categoryName(card)) }
    private var photo: String? { (isBusiness ? ownerStore.cover(card.id.lowercased()) : nil) ?? card.coverUrl }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CachedImage(urlString: photo) { img in img.resizable().scaledToFill() }
                placeholder: { Color.arena }
                .frame(width: 280, height: 196)
                .clipShape(RoundedRectangle(cornerRadius: 22))
                .overlay(alignment: .topLeading) {
                    if let d = plainDistance(card) { DistanceTag(text: d).padding(10) }
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(readableBusinessName(card.name))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Color.verde900)
                    .lineLimit(1)
                if let cat = touristKind ?? card.category, !cat.isEmpty { CategoryTag(category: cat) }
            }
            .padding(.horizontal, 4)
        }
        .task(id: card.id) { if isBusiness { await ownerStore.loadIfNeeded(card.id.lowercased()) } }
        .frame(width: 280)
    }
}

/// Fila de negocio: foto cuadrada, nombre, categoría y distancia, con flecha.
struct BusinessRow: View {
    let card: APIPlaceCard
    /// Sin flecha cuando la fila no se puede tocar (p. ej. el mapa de ubicación).
    var showsChevron: Bool = true
    @ObservedObject private var ownerStore = OwnerPhotoStore.shared

    var body: some View {
        HStack(spacing: 14) {
            // Portada del dueño primero, como la ficha del negocio (Keyla, 3 Dic 2026).
            CachedImage(urlString: ownerStore.cover(card.id.lowercased()) ?? card.coverUrl) { img in img.resizable().scaledToFill() }
                placeholder: { Color.arena }
                .frame(width: 76, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 5) {
                Text(readableBusinessName(card.name))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.verde900)
                    .lineLimit(1)
                if let cat = card.category, !cat.isEmpty { CategoryTag(category: cat) }
                if let d = plainDistance(card) { DistanceTag(text: d) }
            }
            Spacer(minLength: 4)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.inkMuted)
            }
        }
        .task(id: card.id) { await ownerStore.loadIfNeeded(card.id.lowercased()) }
        .padding(10)
        .background(Color.hueso, in: RoundedRectangle(cornerRadius: 18))
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

/// Fila de servicio: foto, nombre del servicio, «por <negocio>», categoría y precio.
struct ServiceRow: View {
    let tile: LocalProductTile

    private var cover: String? {
        let own = tile.pres?.photos?.first?.url ?? tile.pres?.photoUrl
        return (own?.isEmpty == false ? own : nil) ?? tile.product.coverUrl
    }
    private var price: Double? {
        tile.pres?.price ?? (tile.product.presentations ?? []).filter { $0.visible != false }.compactMap(\.price).min()
    }

    var body: some View {
        HStack(spacing: 14) {
            CachedImage(urlString: cover) { img in img.resizable().scaledToFill() }
                placeholder: { Color.arena }
                .frame(width: 88, height: 88)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 4) {
                Text(tile.product.name)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.verde900)
                    .lineLimit(2)
                (Text("por ").foregroundStyle(Color.inkMuted) + Text(readableBusinessName(tile.card.name)).fontWeight(.semibold).foregroundStyle(Color.verde900))
                    .font(.system(size: 13))
                    .lineLimit(1)
                if let cat = tile.card.category, !cat.isEmpty { CategoryTag(category: cat, size: 14) }
                if let price {
                    (Text(PlaceGuideDetailSheet.soles(price)).font(.system(size: 17, weight: .bold)).foregroundStyle(Color.verde900)
                     + Text((tile.pres?.label).map { " · \($0)" } ?? "").font(.system(size: 13)).foregroundStyle(Color.inkMuted))
                }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.inkMuted)
        }
        .padding(10)
        .background(Color.hueso, in: RoundedRectangle(cornerRadius: 18))
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

/// Tarjeta de la cuadrícula «Más para descubrir».
struct DiscoverGridCard: View {
    let card: APIPlaceCard

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.arena
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    CachedImage(urlString: card.coverUrl) { img in img.resizable().scaledToFill() }
                        placeholder: { Color.arena }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .overlay(alignment: .topLeading) {
                    if card.delivers == true {
                        Text("A domicilio")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).frame(height: 24)
                            .background(Color.verde900, in: Capsule())
                            .padding(10)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(readableBusinessName(card.name))
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.verde900)
                    .lineLimit(1)
                if let cat = card.category, !cat.isEmpty { CategoryTag(category: cat, size: 14) }
            }
            .padding(.horizontal, 2)
        }
    }
}

/// Tarjeta de producto sobre fondo verde («Productos locales»).
struct SourceProductCard: View {
    let tile: LocalProductTile

    private var cover: String? {
        let own = tile.pres?.photos?.first?.url ?? tile.pres?.photoUrl
        return (own?.isEmpty == false ? own : nil) ?? tile.product.coverUrl
    }
    private var price: Double? {
        tile.pres?.price ?? (tile.product.presentations ?? []).filter { $0.visible != false }.compactMap(\.price).min()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CachedImage(urlString: cover) { img in img.resizable().scaledToFill() }
                placeholder: { Color.white }
                .frame(width: 156, height: 156)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 18))
            Text(tile.product.name)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text("de \(readableBusinessName(tile.card.name))")
                .font(.system(size: 13))
                .foregroundStyle(Color.verde300)
                .lineLimit(1)
            if let price {
                (Text(PlaceGuideDetailSheet.soles(price)).font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                 + Text((tile.pres?.label).map { " · \($0)" } ?? "").font(.system(size: 13)).foregroundStyle(Color.verde300))
            }
        }
        .frame(width: 156, alignment: .leading)
    }
}

/// Píldora con check sobre verde («Sin intermediarios», «Precio local»).
struct ClaimPill: View {
    let text: String
    var body: some View {
        HStack(spacing: 6) {
            BuddyIcon(name: .listo, size: 14, color: .terracota300, duotone: false)
            Text(text).font(.system(size: 13, weight: .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Color.verde700, in: Capsule())
    }
}

/// «Estás en Lima»: nombre de la ciudad donde está el usuario (una sola consulta al geocodificador).
@MainActor
final class UserCityResolver: ObservableObject {
    static let shared = UserCityResolver()
    @Published private(set) var city: String?
    private var resolvedFor: CLLocation?

    func resolve(_ location: CLLocation?) {
        guard let location else { return }
        if let prev = resolvedFor, prev.distance(from: location) < 2000 { return }
        resolvedFor = location
        Task {
            let marks = try? await CLGeocoder().reverseGeocodeLocation(location)
            let name = marks?.first?.locality ?? marks?.first?.subAdministrativeArea
            if let name { city = name }
        }
    }
}
