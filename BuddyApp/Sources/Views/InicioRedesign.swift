import Combine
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
    /// Alto bajo la hora que la foto cubre sin que el contenido baje (la página ya no
    /// pasa debajo de la hora: así no salta al soltar la recarga, 13 Dic 2026).
    var bleed: CGFloat = 0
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
        // Foto del pueblo de cerca, diseño L «Verde + pueblo de cerca» (Keyla, 9 Dic 2026).
        // Al jalar hacia abajo la foto crece hacia arriba y no se ve su borde (Keyla, 13 Dic 2026).
        .background {
            GeometryReader { g in
                let up = bleed + max(0, g.frame(in: .global).minY - bleed)
                PhotoBackground(imageName: "FondoPueblo", top: 0.72, mid: 0.35, bottom: 0.55, midLocation: 0.45)
                    .frame(width: g.size.width, height: g.size.height + up)
                    .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 28, bottomTrailingRadius: 28))
                    .offset(y: -up)
            }
        }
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
                if !eyebrow.isEmpty {
                    Text(eyebrow.uppercased())
                        .font(.system(size: 11, weight: .bold)).tracking(1.1)
                        .foregroundStyle(onDark ? Color.terracota300 : Color.terracota600)
                }
                Text(title)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(onDark ? .white : Color.tituloVerde)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(onDark ? Color.verde300 : Color.inkMuted)
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
            }
            Spacer(minLength: 8)
            if let onSeeAll {
                Button(action: onSeeAll) {
                    HStack(spacing: 4) {
                        // Enlace de texto, no píldora (diseño «Después», 13 Dic 2026).
                        Text("Ver todos")
                        Image(systemName: "arrow.right").font(.system(size: 12, weight: .bold))
                    }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(onDark ? .white : Color.verde900)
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
                // Si el servicio se llama como el negocio, el título es el tipo de servicio:
                // «Transporte con conductor» / «por Mashin» (Inicio · Versión final).
                let sameName = tile.product.name.lowercased() == readableBusinessName(tile.card.name).lowercased()
                    || tile.product.name.lowercased() == tile.card.name.lowercased()
                let typeTitle = sameName ? tile.card.category.flatMap { $0.isEmpty ? nil : $0 } : nil
                Text(typeTitle ?? tile.product.name)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.verde900)
                    .lineLimit(2)
                (Text("por ").foregroundStyle(Color.inkMuted) + Text(readableBusinessName(tile.card.name)).fontWeight(.semibold).foregroundStyle(Color.verde900))
                    .font(.system(size: 13))
                    .lineLimit(1)
                if typeTitle == nil, let cat = tile.card.category, !cat.isEmpty { CategoryTag(category: cat, size: 14) }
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
        .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

/// Viajes entre ciudades (Keyla, 17 Dic 2026): un servicio llamado «Viaje Lima → Villa Rica»
/// es una ruta. En Villa Rica se sugiere la vuelta a Lima; en otro lugar o sin ubicación, Lima → Villa Rica.
enum TransportRoutes {
    /// «Viaje Lima → Villa Rica» → ("Lima", "Villa Rica"); nil si el nombre no tiene flecha.
    static func route(_ name: String) -> (from: String, to: String)? {
        let parts = name.components(separatedBy: "→")
        guard parts.count == 2 else { return nil }
        var from = parts[0].trimmingCharacters(in: .whitespaces)
        if from.lowercased().hasPrefix("viaje ") { from = String(from.dropFirst(6)) }
        let to = parts[1].trimmingCharacters(in: .whitespaces)
        return from.isEmpty || to.isEmpty ? nil : (from, to)
    }
    /// La ruta principal: sale de Villa Rica si la persona está allí; si no, va a Villa Rica.
    static func main(_ tiles: [LocalProductTile], inVillaRica: Bool) -> LocalProductTile? {
        let routes = tiles.filter { route($0.product.name) != nil }
        func starts(_ t: LocalProductTile, at city: String) -> Bool {
            route(t.product.name)?.from.localizedCaseInsensitiveCompare(city) == .orderedSame
        }
        func ends(_ t: LocalProductTile, at city: String) -> Bool {
            route(t.product.name)?.to.localizedCaseInsensitiveCompare(city) == .orderedSame
        }
        let pick = inVillaRica ? routes.first { starts($0, at: "Villa Rica") } : routes.first { ends($0, at: "Villa Rica") }
        return pick ?? routes.first
    }
}

/// La salida principal arriba de «Transporte» (tablero «Inicio · Transporte primero»).
/// Sin autos ni fechas cargadas todavía: «Próxima salida por planificar» y «Planificar viaje».
struct TransportRouteCard: View {
    let tile: LocalProductTile
    let onPlan: () -> Void

    var body: some View {
        let r = TransportRoutes.route(tile.product.name) ?? ("", "")
        VStack(alignment: .leading, spacing: 16) {
            Label("Próxima salida por planificar", systemImage: "calendar")
                .font(.system(size: 13, weight: .bold)).foregroundStyle(Color.verde900.opacity(0.85))
            HStack(spacing: 10) {
                Text(r.from).font(.system(size: 22, weight: .heavy)).foregroundStyle(Color.verde900)
                HStack(spacing: 6) {
                    Circle().stroke(Color.verde900, lineWidth: 2).frame(width: 8, height: 8)
                    dashes
                    BuddyIcon(name: .transporte, size: 18)
                    dashes
                    Circle().fill(Color.verde900).frame(width: 9, height: 9)
                }
                .accessibilityHidden(true)
                Text(r.to).font(.system(size: 22, weight: .heavy)).foregroundStyle(Color.verde900)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("De \(r.from) a \(r.to)")
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if let price = tile.pres?.price {
                        (Text(BuddyFormat.priceShort(price)).font(.system(size: 22, weight: .heavy)).foregroundStyle(Color.verde900)
                         + Text(" por asiento").font(.system(size: 13)).foregroundStyle(Color.inkMuted))
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Text("por \(readableBusinessName(tile.card.name))").font(.system(size: 13)).foregroundStyle(Color.inkMuted).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button(action: onPlan) {
                    HStack(spacing: 6) {
                        Text("Planificar viaje").font(.system(size: 15, weight: .bold)).lineLimit(1).fixedSize()
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold))
                    }
                    .foregroundStyle(.white).padding(.horizontal, 20).frame(height: 48)
                    .background(Color.verde700, in: Capsule())  // el verde del buscador (Keyla, 17 Dic 2026)
                }
                .buttonStyle(.pressable)
            }
        }
        .padding(18)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 24))
    }

    private var dashes: some View {
        Line().stroke(style: StrokeStyle(lineWidth: 2, dash: [4, 3])).foregroundStyle(Color(hex: "C9D3CE")).frame(height: 2)
    }
    private struct Line: Shape {
        func path(in rect: CGRect) -> Path { Path { p in p.move(to: CGPoint(x: 0, y: rect.midY)); p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) } }
    }
}

/// Tarjeta de un tour o viaje en la sección «Transporte» de Inicio
/// (tablero «Inicio · Transporte primero», 17 Dic 2026). Con ícono y no con foto:
/// los tours de un negocio suelen llevar la misma foto del local.
struct TransportCard: View {
    let tile: LocalProductTile
    /// Con más de un negocio, la tarjeta dice de quién es.
    var showsBusiness = false

    /// «Tour Villa Rica en auto» → «Tour Villa Rica»: la fila ya se llama «Tours en auto».
    static func shortName(_ name: String) -> String {
        name.lowercased().hasSuffix(" en auto") ? String(name.dropLast(8)) : name
    }
    /// «4 asientos por auto» si todos los tours tienen el mismo grupo; nil si no.
    static func seatsLine(_ tiles: [LocalProductTile]) -> String? {
        let seats = Set(tiles.compactMap { t in (t.product.presentations ?? []).filter { $0.visible != false }.compactMap(OfferUnits.groupSeats).max() })
        guard seats.count == 1, let n = seats.first else { return nil }
        return "\(n) asientos por auto"
    }

    private var cover: String? {
        let own = tile.pres?.photos?.first?.url ?? tile.pres?.photoUrl
        return (own?.isEmpty == false ? own : nil) ?? tile.product.coverUrl
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // La foto del servicio en lugar del ícono (Keyla, 18 Dic 2026); sin foto, el auto.
            Group {
                if let url = cover {
                    CachedImage(urlString: url) { img in img.resizable().scaledToFill() } placeholder: { Color.paleSage }
                } else {
                    Image(systemName: "car").font(.system(size: 22, weight: .medium)).foregroundStyle(Color.verde900)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paleSage)
                }
            }
            .frame(width: 76, height: 76)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 2) {
                Text(TransportCard.shortName(tile.product.name)).font(.system(size: 17, weight: .heavy)).foregroundStyle(Color.verde900)
                    .lineLimit(2).multilineTextAlignment(.leading)
                if let price = tile.pres?.price {
                    (Text(BuddyFormat.priceShort(price)).font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                     + Text((tile.pres?.label).map { " \($0)" } ?? "").font(.system(size: 15)).foregroundStyle(Color.inkMuted))
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            // Sin espacio vacío al final: la tarjeta mide lo que muestra (Keyla, 17 Dic 2026).
            if showsBusiness {
                Text("por \(readableBusinessName(tile.card.name))").font(.system(size: 13)).foregroundStyle(Color.inkMuted).lineLimit(1)
            }
        }
        .padding(16)
        .frame(width: 178, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 22))
        .contentShape(RoundedRectangle(cornerRadius: 22))
        .accessibilityElement(children: .combine)
    }
}

/// Tarjeta de la cuadrícula «Más para descubrir».
struct DiscoverGridCard: View {
    let card: APIPlaceCard
    /// Carrusel «Negocios» de Inicio (Keyla, 12 Dic 2026): caja clara alrededor y
    /// «Categoría · distancia» en una línea gris.
    var boxed = false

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
                // La distancia va sobre la foto para que el nombre no se corte (Versión final).
                .overlay(alignment: .bottomLeading) {
                    if boxed, let d = plainDistance(card) {
                        HStack(spacing: 3) {
                            BuddyIcon(name: .distancia, size: 11, color: .terracota300, duotone: false)
                            Text(d).font(.system(size: 11.5, weight: .bold)).foregroundStyle(Color.verde900)
                        }
                        .padding(.leading, 7).padding(.trailing, 9).frame(height: 24)
                        .background(Color.white.opacity(0.95), in: Capsule())
                        .padding(8)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(readableBusinessName(card.name))
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.verde900)
                    .lineLimit(1)
                if boxed {
                    if let cat = card.category, !cat.isEmpty {
                        // Con el ícono del tipo de negocio (Keyla, 14 Dic 2026).
                        HStack(spacing: 5) {
                            CategoryGlyph(category: cat, size: 14, color: .inkMuted)
                            Text(cat).font(.system(size: 12.5)).foregroundStyle(Color.inkMuted).lineLimit(1)
                        }
                    }
                } else if let cat = card.category, !cat.isEmpty { CategoryTag(category: cat, size: 14) }
            }
            .padding(.horizontal, 2)
        }
        .padding(boxed ? 12 : 0)
        .background { if boxed { RoundedRectangle(cornerRadius: 24).fill(Color.white) } }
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
                .frame(width: 176, height: 176)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 18))
            Text(tile.product.name)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                // Hasta dos líneas, sin dejar un hueco bajo los nombres cortos (Keyla, 15 Dic 2026).
                .lineLimit(2).minimumScaleFactor(0.9)
                .multilineTextAlignment(.leading)
            Text("de \(readableBusinessName(tile.card.name))")
                .font(.system(size: 13))
                .foregroundStyle(Color.verde300)
                .lineLimit(1)
            if let price {
                (Text(PlaceGuideDetailSheet.soles(price)).font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                 + Text((tile.pres?.label).map { " · \($0)" } ?? "").font(.system(size: 13)).foregroundStyle(Color.verde300))
            }
        }
        .frame(width: 176, alignment: .leading)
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
        // Cristal claro sobre la foto (Inicio · Versión final, 13 Dic 2026).
        .background(Color.white.opacity(0.14), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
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


/// Foto de fondo con un velo verde Buddy encima, para que el texto blanco se lea
/// (diseño L «Verde + pueblo de cerca», Keyla, 9 Dic 2026). La foto llena la caja
/// centrada, como `object-fit: cover`.
struct PhotoBackground: View {
    let imageName: String
    var urlString: String? = nil
    var top: Double
    var mid: Double
    var bottom: Double
    var midLocation: Double = 0.5
    var tint: Color = .verde900

    var body: some View {
        tint
            .overlay {
                if let urlString {
                    CachedImage(urlString: urlString) { $0.resizable().scaledToFill() }
                        placeholder: { Image(imageName).resizable().scaledToFill() }
                        .id(urlString).transition(.opacity)
                } else {
                    Image(imageName).resizable().scaledToFill()
                }
            }
            .animation(.easeInOut(duration: 0.35), value: urlString)
            .clipped()
            .overlay(LinearGradient(stops: [
                .init(color: tint.opacity(top), location: 0),
                .init(color: tint.opacity(mid), location: midLocation),
                .init(color: tint.opacity(bottom), location: 1),
            ], startPoint: .top, endPoint: .bottom))
            .accessibilityHidden(true)
    }
}

/// «Así funciona»: solo la primera vez en Inicio, hasta que la persona la cierra
/// (diseño «Inicio · Primera vez», Keyla, 12 Dic 2026).
struct FirstVisitCard: View {
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("ASÍ FUNCIONA")
                        .font(.system(size: 11, weight: .bold)).tracking(1.1)
                        .foregroundStyle(Color.terracota600)
                    Text("Tu viaje, con la gente del lugar")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Color.verde900)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 8)
                Button(action: onClose) {
                    BuddyIcon(name: .cerrar, size: 14)
                        .frame(width: 32, height: 32)
                        .background(Color.lienzo, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .padding(-6)
                .accessibilityLabel("Cerrar")
            }
            row(Image(systemName: "magnifyingglass"), icon: .buscar, "Descubre", "Negocios y lugares recomendados")
            row(nil, icon: .consultar, "Escribe por el chat", "Pide, reserva o pregunta")
            row(Image(systemName: "creditcard"), icon: nil, "Paga directo al negocio", "Acuerdas el pago por chat")
            Text("Villa Rica es el primer destino de Buddy. Pronto llegarán más.")
                .font(.system(size: 13))
                .foregroundStyle(Color.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Rectangle().fill(Color.pista).frame(height: 1) }
        }
        .padding(18)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 22))
        .shadow(color: Color.verde900.opacity(0.05), radius: 4, y: 1)
        .padding(.horizontal, Spacing.edge)
    }

    /// Un paso: ícono propio si existe; si no, SF Symbol.
    private func row(_ sf: Image?, icon: BuddyIconName?, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 12) {
            Group {
                if let icon { BuddyIcon(name: icon, size: 20) }
                else if let sf { sf.font(.system(size: 17, weight: .medium)).foregroundStyle(Color.verde900) }
            }
            .frame(width: 40, height: 40)
            .background(Color.salvia100, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 14, weight: .bold)).foregroundStyle(Color.verde900)
                Text(detail).font(.system(size: 13)).foregroundStyle(Color.inkMuted)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}


// MARK: – Prueba «Inicio · Propuesta final (Océano)» (Keyla, 13 Dic 2026)

extension Color {
    static let oceano      = Color(hex: "1F4A42")   // base oscura = color base de la app (13 Dic 2026)
    static let oceanoFondo = Color(hex: "EDF1F0")   // fondo de Inicio
    static let oceanoTile  = Color(hex: "DCE5E4")   // fondo de los íconos de categoría
    static let oceanoArena = Color(hex: "D2AF94")
}

/// Cabecera de Inicio: tarjeta con los lugares turísticos que se deslizan
/// (propuesta «Inicio · Propuesta final (Océano)», Keyla, 13 Dic 2026).
struct TouristHero: View {
    /// Alto bajo la hora que la foto también cubre.
    var bleed: CGFloat = 0
    /// Tarjeta bajo «Lugares turísticos» (diseño «Inicio · Cabecera clara B», 14 Dic 2026):
    /// esquinas redondas, sin logo ni ubicación encima, sin estirarse al jalar.
    var inCard = false
    let places: [APIPlaceCard]
    var kinds: [String: String] = [:]
    let locationLabel: String
    let onTapLocation: () -> Void
    var destinationOptions: [HomeDestinationOption] = []
    let onOpen: (APIPlaceCard) -> Void
    @State private var page = 0
    /// Posición en el carrusel con una copia del último al inicio y del primero al final:
    /// así después del último sigue el primero, sin fin (Keyla, 14 Dic 2026).
    @State private var slot = 1
    private var loops: Bool { shown.count > 1 }
    private var slotCount: Int { loops ? shown.count + 2 : shown.count }
    private func slotPlace(_ s: Int) -> Int { loops ? (s - 1 + shown.count) % shown.count : s }
    @State private var stretch: CGFloat = 0
    /// Aviso de que se puede deslizar: solo la primera vez (Keyla, 14 Dic 2026).
    @SavedSetting("inicio.touristSwipeHintSeen") private var swipeHintSeen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hinting = false
    var onPhoto: (String?) -> Void = { _ in }
    @ObservedObject private var ownerStore = OwnerPhotoStore.shared
    static let height: CGFloat = 600  // más alta, con el buscador dentro de la foto (diseño «Después» v2, 13 Dic 2026)
    static let cardHeight: CGFloat = 405  // con el título afuera, cabe entera sobre el menú (Keyla, 15 Dic 2026)

    private var shown: [APIPlaceCard] { Array(places.prefix(6)) }

    private func photo(_ c: APIPlaceCard) -> String? {
        let isBusiness = !HomeRowsView.touristCategories.contains(HomeRowsView.categoryName(c))
        return (isBusiness ? ownerStore.cover(c.id.lowercased()) : nil) ?? c.coverUrl
    }

    // La misma píldora que la cabecera anterior (Keyla, 13 Dic 2026).
    private var pill: some View {
        HStack(spacing: 6) {
            BuddyIcon(name: .distancia, size: 15, color: .terracota300, duotone: false)
            Text(locationLabel).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
        }
        .foregroundStyle(Color.salvia100)
        .padding(.horizontal, 11)
        .frame(height: 34)
        .foregroundStyle(.white)
        .background(Color.black.opacity(0.38), in: Capsule())  // se lee sobre fotos claras (diseño «Después»)
        .contentShape(Capsule())
    }

    private func slide(_ c: APIPlaceCard, first: Bool) -> some View {
        ZStack(alignment: .bottomLeading) {
            Color.oceano
                .overlay(CachedImage(urlString: photo(c)) { $0.resizable().scaledToFill() } placeholder: { Color.oceano })
                .clipped()
                .overlay(LinearGradient(stops: inCard ? [
                    // Sin difuminado verde en los bordes (Keyla, 15 Dic 2026):
                    // los textos se leen por su propia sombra.
                    .init(color: .clear, location: 0),
                    .init(color: .clear, location: 1),
                ] : [
                    // Arriba más oscuro: la hora y la ubicación se leen en blanco (Keyla, 13 Dic 2026).
                    // Sombra casi negra y más suave, no verde (Keyla, 13 Dic 2026).
                    .init(color: Color(hex: "112A25").opacity(0.6), location: 0),
                    .init(color: Color.black.opacity(0), location: 0.28),
                    .init(color: Color.black.opacity(0), location: 0.45),
                    // Abajo con más #1F4A42 (Keyla, 13 Dic 2026).
                    .init(color: Color(hex: "112A25").opacity(0.65), location: 0.7),
                    .init(color: Color(hex: "112A25").opacity(0.95), location: 1),
                ], startPoint: .top, endPoint: .bottom))
            VStack(alignment: .leading, spacing: 8) {
                // El tipo de lugar va en la etiqueta, donde decía «Lugar turístico» (Keyla, 13 Dic 2026).
                let kind = (kinds[c.id.lowercased()] ?? c.category).flatMap { $0.isEmpty ? nil : $0 } ?? "Lugar turístico"
                Text(readableBusinessName(c.name)).font(.system(size: inCard ? 30 : 34, weight: .heavy))
                    .lineLimit(2).minimumScaleFactor(0.7)
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                // El tipo en texto con un ícono pequeño: «Mercados · a 281 m» (diseño «Después»).
                HStack(spacing: 6) {
                    if let icon = CategoryIcon.buddyIcon(for: kind) {
                        BuddyIcon(name: icon, size: 15, color: .terracota300, duotone: false)
                    } else {
                        Image(systemName: CategoryIcon.symbol(for: kind)).font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.terracota300)
                    }
                    Text([kind, plainDistance(c).map { "a \($0)" }].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 14.5, weight: .medium)).opacity(0.95)
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(inCard ? 0.55 : 0), radius: 3, y: 1)
            .shadow(color: .black.opacity(inCard ? 0.45 : 0), radius: 12)
            .padding(.horizontal, 20).padding(.bottom, inCard ? 41 : 140)
        }
        .contentShape(Rectangle())
        .task(id: c.id) { await ownerStore.loadIfNeeded(c.id.lowercased()) }
    }

    var body: some View {
        // Llega hasta arriba (detrás de la hora) y crece al jalar (Keyla, 13 Dic 2026).
        // `stretch` solo cambia al jalar hacia abajo: al hacer scroll normal la portada
        // ya no se rearma en cada cuadro, que era lo que trababa el movimiento (14 Dic 2026).
        if inCard {
            card(0)
                .frame(height: Self.cardHeight)
                .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        } else {
        let up = bleed + stretch
        card(up)
            .frame(height: Self.height + up)
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 32, bottomTrailingRadius: 32))
            .offset(y: -up)
            .frame(height: Self.height, alignment: .top)
            .onGeometryChange(for: CGFloat.self) { max(0, $0.frame(in: .global).minY - bleed) } action: { stretch = $0 }
        }
    }

    /// La primera vez, la tarjeta pasa sola al siguiente lugar y vuelve,
    /// para que se note que se puede deslizar. Nunca más después.
    private func showSwipeHint() async {
        guard inCard, !swipeHintSeen, !reduceMotion, shown.count > 1, page == 0 else { return }
        try? await Task.sleep(for: .seconds(1.2))
        guard !Task.isCancelled, page == 0, !swipeHintSeen else { return }
        swipeHintSeen = true
        hinting = true
        withAnimation(.easeInOut(duration: 0.55)) { slot = 2 }
        try? await Task.sleep(for: .seconds(1.1))
        withAnimation(.easeInOut(duration: 0.55)) { slot = 1 }
        try? await Task.sleep(for: .seconds(0.6))
        hinting = false
    }

    private func card(_ up: CGFloat) -> some View {
        ZStack {
            Color(hex: "112A25")  // fondo mientras cargan las fotos
            TabView(selection: $slot) {
                ForEach(0..<slotCount, id: \.self) { si in
                    let i = slotPlace(si)
                    let c = shown[i]
                    // Toque, no botón: al jalar la foto hacia abajo el botón se disparaba
                    // al soltar y abría el lugar (13 Dic 2026). Un toque se cancela al moverse.
                    slide(c, first: i == 0)
                        .contentShape(Rectangle())
                        .onTapGesture { onOpen(c) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { onOpen(c) }
                        .tag(si)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            // Productos usa la misma foto del lugar que se ve aquí (Keyla, 13 Dic 2026).
            .onAppear { if shown.indices.contains(page) { onPhoto(photo(shown[page])) } }
            .onChange(of: page) { _, i in
                if shown.indices.contains(i) { onPhoto(photo(shown[i])) }
                if !hinting { swipeHintSeen = true }  // ya deslizó solo: no hace falta el aviso
            }
            .onChange(of: slot) { _, s in
                guard !shown.isEmpty else { return }
                page = slotPlace(s)
                // En una copia (antes del primero o después del último): saltar sin
                // animación al lugar real, cuando ya terminó de deslizar.
                if loops && (s == 0 || s == shown.count + 1) {
                    let real = s == 0 ? shown.count : 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        guard slot == s else { return }
                        var t = Transaction(); t.disablesAnimations = true
                        withTransaction(t) { slot = real }
                    }
                }
            }
            .onAppear { if !loops { slot = 0 } }
            .task(id: shown.count) { slot = loops ? 1 : 0; page = 0; await showSwipeHint() }
            VStack {
                // Arriba: saludo y ubicación (sin campana: la app aún no tiene avisos).
                if !inCard { HStack {
                    // Logo de Buddy en vez de «Hola, …» (Keyla, 13 Dic 2026).
                    Image("BuddyLogoWhite").resizable().scaledToFit().frame(height: 28)
                        .accessibilityLabel("Buddy")
                    Spacer()
                    if destinationOptions.isEmpty {
                        Button(action: onTapLocation) { pill }.buttonStyle(.pressable)
                            .accessibilityLabel(locationLabel)
                            .accessibilityHint("Ubicación")
                    } else {
                        Menu {
                            ForEach(destinationOptions) { o in
                                Button { Haptic.select(); o.select() } label: {
                                    if o.selected { Label(o.title, systemImage: "checkmark") } else { Text(o.title) }
                                }
                            }
                        } label: { pill }
                        .accessibilityLabel(locationLabel)
                        .accessibilityHint("Elige tu destino")
                    }
                } }
                Spacer()
                // Abajo: «Ver detalles ›» a la izquierda y los puntos a la derecha (diseño «Después»).
                if !shown.isEmpty { HStack {
                    if !inCard { Button { if shown.indices.contains(page) { onOpen(shown[page]) } } label: {
                        HStack(spacing: 6) {
                            Text("Ver detalles")
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold))
                        }
                        .font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    Spacer() }
                    HStack(spacing: 5) {
                        ForEach(0..<shown.count, id: \.self) { i in
                            Capsule().fill(Color.white.opacity(i == page ? 1 : 0.6))
                                .frame(width: i == page ? 20 : 5, height: 5)
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: page)
                    .accessibilityHidden(true)
                    if inCard { Spacer() }
                }
                .padding(.bottom, inCard ? 24 : 92) }
            }
            // El logo y la ubicación se quedan arriba al jalar (prueba 13 Dic 2026).
            .padding(.top, inCard ? 0 : bleed + 14).padding(.leading, 20).padding(.trailing, 16)
            .zIndex(1)
        }
    }
}

/// Una pieza del feed «Descubre un poco más»: un lugar o negocio, o un producto o servicio.
enum DiscoverFeedItem {
    case place(APIPlaceCard, tourist: Bool)
    case tile(LocalProductTile)
}

/// Tarjeta del feed de dos columnas (propuesta Océano, 13 Dic 2026).
struct DiscoverFeedTile: View {
    let item: DiscoverFeedItem
    let ratio: CGFloat
    @ObservedObject private var ownerStore = OwnerPhotoStore.shared

    private var photo: String? {
        switch item {
        case .place(let c, let tourist):
            return (tourist ? nil : ownerStore.cover(c.id.lowercased())) ?? c.coverUrl
        case .tile(let t):
            let own = t.pres?.photos?.first?.url ?? t.pres?.photoUrl
            return (own?.isEmpty == false ? own : nil) ?? t.product.coverUrl
        }
    }
    private var name: String {
        switch item {
        case .place(let c, _): return readableBusinessName(c.name)
        case .tile(let t):
            // Si el producto se llama como el negocio («Mashin»), se muestra el tipo (prueba 13 Dic 2026).
            let same = t.product.name.lowercased() == readableBusinessName(t.card.name).lowercased()
                || t.product.name.lowercased() == t.card.name.lowercased()
            if same, let cat = t.card.category, !cat.isEmpty { return cat }
            return t.product.name
        }
    }
    /// Verde = negocio, naranja = lugar (como en la propuesta).
    private var dot: Color {
        if case .place(_, true) = item { return Color(hex: "E8894E") }
        return Color(hex: "2F7A4F")
    }

    @ViewBuilder private var line: some View {
        switch item {
        case .place(let c, _):
            Text([c.category, plainDistance(c)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
        case .tile(let t):
            let price = t.pres?.price ?? (t.product.presentations ?? []).filter { $0.visible != false }.compactMap(\.price).min()
            (Text(price.map { PlaceGuideDetailSheet.soles($0) } ?? "").bold().foregroundColor(Color.oceano)
             + Text("\(price == nil ? "" : " · ")\(readableBusinessName(t.card.name))"))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.oceanoTile
                .aspectRatio(ratio, contentMode: .fit)
                .overlay(CachedImage(urlString: photo) { $0.resizable().scaledToFill() } placeholder: { Color.oceanoTile })
                .clipShape(RoundedRectangle(cornerRadius: 20))
            Text(name).font(.system(size: 14, weight: .bold)).foregroundStyle(Color.oceano).lineLimit(1)
                .padding(.top, 4)
            HStack(spacing: 5) {
                // Ícono de la categoría en vez del puntito (Keyla, 13 Dic 2026).
                let cat: String? = { switch item { case .place(let c, _): return c.category; case .tile(let t): return t.card.category } }()
                if let cat, let icon = CategoryIcon.buddyIcon(for: cat) {
                    BuddyIcon(name: icon, size: 14, color: dot, duotone: false)
                } else {
                    Image(systemName: CategoryIcon.symbol(for: cat ?? "")).font(.system(size: 10, weight: .semibold)).foregroundStyle(dot)
                }
                line.font(.system(size: 12)).foregroundStyle(Color.inkMuted).lineLimit(1)
            }
        }
        .task(id: name) { if case .place(let c, false) = item { await ownerStore.loadIfNeeded(c.id.lowercased()) } }
    }
}


/// Hora en blanco sobre la portada de Inicio y oscura en el resto (13 Dic 2026).
enum InicioStatusBar {
    static var wantsLight = false
    static func apply(_ light: Bool) {
        let style: UIStatusBarStyle = light ? .lightContent : .darkContent
        DispatchQueue.main.async { UIApplication.shared.statusBarStyle = style }
    }
}


extension InicioStatusBar {
    /// Escucha la pestaña elegida: fuera de Inicio la hora vuelve a oscura.
    static let tabWatcher = AppRouter.shared.$selectedTab.removeDuplicates().sink { tab in
        apply(tab == .inicio && wantsLight)
    }
}


extension Color {
    /// Verde oscuro de títulos de sección y menú de abajo (#1F4A42, Keyla 13 Dic 2026).
    static let tituloVerde = Color(hex: "1F4A42")
}

/// Cabecera clara de Inicio (diseño «Inicio · Cabecera clara B», Keyla 14 Dic 2026):
/// mismo fondo de la página, logo en verde, ubicación en píldora blanca y el buscador.
struct LightHomeHeader<Search: View>: View {
    let locationLabel: String
    let onTapLocation: () -> Void
    var destinationOptions: [HomeDestinationOption] = []
    @ViewBuilder let search: () -> Search

    private var pill: some View {
        HStack(spacing: 5) {
            BuddyIcon(name: .distancia, size: 15, color: Color(hex: "E07A45"), duotone: false)
            Text(locationLabel).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
        }
        .foregroundStyle(Color.verde900)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Color.white, in: Capsule())
        .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
        .contentShape(Capsule())
    }

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                Image("BuddyLogoWhite").renderingMode(.template).resizable().scaledToFit()
                    .foregroundStyle(Color.verde900)  // más oscuro (Keyla, 15 Dic 2026)
                    .frame(height: 28)
                    .accessibilityLabel("Buddy")
                Spacer()
                if destinationOptions.isEmpty {
                    Button(action: onTapLocation) { pill }.buttonStyle(.pressable)
                        .accessibilityLabel(locationLabel)
                        .accessibilityHint("Ubicación")
                } else {
                    Menu {
                        ForEach(destinationOptions) { o in
                            Button { Haptic.select(); o.select() } label: {
                                if o.selected { Label(o.title, systemImage: "checkmark") } else { Text(o.title) }
                            }
                        }
                    } label: { pill }
                    .accessibilityLabel(locationLabel)
                    .accessibilityHint("Elige tu destino")
                }
            }
            search()
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
    }
}
