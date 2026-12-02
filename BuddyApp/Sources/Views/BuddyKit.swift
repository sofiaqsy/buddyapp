import SwiftUI
import MapKit

// MARK: - BuddyKit: piezas compartidas del rediseño (Keyla, 1 Dic 2026)
//
// Una sola versión de cada pieza que se repite entre Comunidad, Conexiones y Yo.
// Colores: tokens de DesignSystem (lienzo, lineaSuave, pista, pildora, bordeChip).
//
//  - FilterPill        chip blanco/verde (Comunidad, Conexiones, Guardados)
//  - SegmentedTabs     pestañas en píldora (Mis fotos | Guardados)
//  - OpenStatusText    «Abierto hasta…» / «Cerrado · abre…» desde el horario
//  - SavedPlaceRow     fila de lugar guardado (foto 64, nombre, categoría · distancia, estado, quitar)
//  - ProductTile       tarjeta de producto o servicio (foto, nombre, negocio, precio, Preguntar)
//  - SaveProductButton guardar un producto (panel del lugar)

/// Chip de filtro. `badge` muestra un número en terracota (p. ej. «Sin leer 1»).
struct FilterPill: View {
    let title: String
    var selected = false
    var badge: Int? = nil
    var height: CGFloat = 34
    let action: () -> Void

    var body: some View {
        Button { Haptic.select(); action() } label: {
            HStack(spacing: 6) {
                Text(title).font(.system(size: height > 34 ? 14 : 13, weight: .semibold)).lineLimit(1)
                if let badge, badge > 0 {
                    Text("\(badge)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                        .background(Color.terracotta, in: Capsule())
                }
            }
            .foregroundStyle(selected ? Color.white : Color.verde900)
            .padding(.horizontal, height > 34 ? 16 : 14).frame(height: height)
            .background(selected ? Color.verde900 : Color.white, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Pestañas en píldora: la elegida en blanco con sombra suave.
struct SegmentedTabs: View {
    struct Option: Identifiable, Hashable { let id: String; let label: String }
    let options: [Option]
    @Binding var selection: String
    var onSelect: (String) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { o in
                let on = selection == o.id
                Button {
                    Haptic.select()
                    withAnimation(.easeInOut(duration: 0.18)) { selection = o.id }
                    onSelect(o.id)
                } label: {
                    Text(o.label).font(.system(size: 14, weight: on ? .bold : .semibold))
                        .foregroundStyle(on ? Color.verde900 : Color.inkMuted)
                        .frame(maxWidth: .infinity).frame(height: 38)
                        .background { if on { Capsule().fill(Color.white).shadow(color: .black.opacity(0.08), radius: 1.5, y: 1) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(4)
        .background(Color.pista, in: Capsule())
    }
}

/// Estado según el horario: verde si está abierto, terracota si no. Sin horario, nada.
struct OpenStatusText: View {
    let hours: [DayHours]?
    var alwaysOpen = false

    var body: some View {
        if alwaysOpen {
            Text("Abierto todo el día").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.success)
        } else if let h = hours, !h.isEmpty {
            let open = PlacePublicInfo.isOpenNow(h)
            Text(Self.text(h, open: open)).font(.system(size: 12, weight: .bold))
                .foregroundStyle(open ? Color.success : Color.terracota600).lineLimit(1)
        }
    }

    /// «Abierto hasta las 5:00 p. m.» o «Cerrado · abre mañana 9:00 a. m.».
    static func text(_ h: [DayHours], open: Bool) -> String {
        if open, let d = h.first(where: { $0.day == PlacePublicInfo.today }) {
            return "Abierto hasta las \(HoursSummary.time(d.to))"
        }
        return PlacePublicInfo.nowText(h).replacingOccurrences(of: "Cerrado ahora", with: "Cerrado")
    }
}

/// Ficha de visita de lugares turísticos (horario, abierto todo el día), en caché.
@MainActor final class VisitInfoStore: ObservableObject {
    static let shared = VisitInfoStore()
    @Published private(set) var info: [String: APIClient.VisitInfo] = [:]
    private var asked: Set<String> = []

    func load(_ spotId: String) async {
        guard asked.insert(spotId).inserted else { return }
        if let v = try? await APIClient.shared.fetchVisitInfo(spotId: spotId) { info[spotId] = v }
        else { asked.remove(spotId) }   // sin red: se vuelve a intentar la próxima vez
    }
}

/// Fila de un lugar guardado. Toda la fila abre el lugar; el marcador lo quita.
struct SavedPlaceRow: View {
    let card: APIPlaceCard
    /// nil = sin marcador (p. ej. la tarjeta del mapa).
    var onRemove: (() -> Void)? = nil
    @ObservedObject private var info = SpotInfoStore.shared
    @ObservedObject private var visit = VisitInfoStore.shared

    /// Horario del negocio; si no tiene, el de la ficha turística (Keyla, 1 Dic 2026).
    private var hours: [DayHours]? {
        if let h = info.info[card.id]?.hours, !h.isEmpty { return h }
        return visit.info[card.id]?.hours
    }

    private var subtitle: String {
        let dist = card.distanceMeters.map { $0 < 1000 ? "\($0) m" : String(format: "%.1f km", Double($0) / 1000) }
        return [card.category, dist].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink(value: card) {
                HStack(spacing: 12) {
                    CachedImage(urlString: card.coverUrl) { img in img.resizable().scaledToFill() }
                        placeholder: { Image(systemName: "mappin").foregroundStyle(Color.verde900) }
                        .frame(width: 64, height: 64).background(Color.paleSage)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(card.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900).lineLimit(1)
                        if !subtitle.isEmpty {
                            Text(subtitle).font(.system(size: 12)).foregroundStyle(Color.inkMuted).lineLimit(1)
                        }
                        OpenStatusText(hours: hours, alwaysOpen: visit.info[card.id]?.alwaysOpen == true && hours?.isEmpty != false)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let onRemove {
                Button { Haptic.select(); onRemove() } label: {
                    Image(systemName: "bookmark.fill").font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.verde900)
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Quitar \(card.name) de guardados")
            }
        }
        .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 10)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
        .task {
            await info.load(card.id)
            if info.info[card.id]?.hours?.isEmpty != false { await visit.load(card.id) }
        }
    }
}

// MARK: Productos guardados (migración 049)

/// Copia corta de un producto de un negocio: lo que se guarda y se lista.
struct SavedProduct: Codable, Identifiable, Hashable {
    let productId: String
    var spotId: String?
    let name: String
    var price: String?
    var imageUrl: String?
    var businessName: String?
    var id: String { productId }
}

extension SavedProduct {
    /// Una sola forma de copiar un producto de fincas para guardarlo (panel del lugar e Inicio).
    init(product p: FincasProduct, pres: FincasProduct.Presentation?, spotId: String, businessName: String) {
        let own = pres?.photos?.first?.url ?? pres?.photoUrl
        let price = pres?.price ?? (p.presentations ?? []).filter { $0.visible != false }.compactMap(\.price).min()
        self.init(productId: p.id, spotId: spotId.lowercased(), name: p.name,
                  price: price.map { PlaceGuideDetailSheet.soles($0) },
                  imageUrl: (own?.isEmpty == false ? own : nil) ?? p.coverUrl, businessName: businessName)
    }
    init(tile: LocalProductTile) {
        self.init(product: tile.product, pres: tile.pres, spotId: tile.card.id, businessName: tile.card.name)
    }
}

@MainActor final class SavedProductsStore: ObservableObject {
    static let shared = SavedProductsStore()
    @Published private(set) var items: [SavedProduct] = []
    @Published private(set) var loaded = false
    @Published private(set) var failed = false

    func load() async {
        guard Session.isVerified else { items = []; loaded = true; return }
        do { items = try await APIClient.shared.fetchSavedProducts(); failed = false }
        catch { failed = true }
        loaded = true
    }

    func isSaved(_ id: String) -> Bool { items.contains { $0.productId == id } }

    /// Cambia al instante y vuelve atrás si el servidor falla.
    @discardableResult
    func toggle(_ p: SavedProduct) async -> Bool {
        let was = isSaved(p.productId)
        let before = items
        if was { items.removeAll { $0.productId == p.productId } } else { items.insert(p, at: 0) }
        do { try await APIClient.shared.setProductSaved(p, saved: !was); return true }
        catch { items = before; return false }
    }
}

/// Marcador redondo para guardar un producto (sobre la foto del producto).
struct SaveProductButton: View {
    let product: SavedProduct
    @ObservedObject private var store = SavedProductsStore.shared

    var body: some View {
        let on = store.isSaved(product.productId)
        Button {
            Haptic.select()
            Task { await store.toggle(product) }
        } label: {
            Image(systemName: on ? "bookmark.fill" : "bookmark")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.brand)
                .frame(width: 30, height: 30)
                .background(Color.surface, in: Circle())
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                .padding(6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!Session.isVerified)
        .accessibilityLabel(on ? "Quitar \(product.name) de guardados" : "Guardar \(product.name)")
        .task { if !store.loaded { await store.load() } }
    }
}

/// Tarjeta de producto o servicio guardado: foto, nombre, negocio, precio y «Preguntar».
struct ProductTile: View {
    let product: SavedProduct
    let onAsk: () -> Void
    var onRemove: (() -> Void)? = nil
    /// Tocar la tarjeta abre el detalle del producto (el mismo de Inicio, 2 Dic 2026).
    var onOpen: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CachedImage(urlString: product.imageUrl) { img in img.resizable().scaledToFill() }
                placeholder: { Image(systemName: "bag").foregroundStyle(Color.verde900) }
                .frame(maxWidth: .infinity).frame(height: 120)
                .background(Color.paleSage)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .topTrailing) {
                    if let onRemove {
                        Button { Haptic.select(); onRemove() } label: {
                            Image(systemName: "bookmark.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.brand)
                                .frame(width: 30, height: 30).background(Color.surface, in: Circle()).padding(6)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Quitar \(product.name) de guardados")
                    }
                }
            Text(product.name).font(.system(size: 14, weight: .bold)).foregroundStyle(Color.verde900)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            if let b = product.businessName {
                Text(b).font(.system(size: 12)).foregroundStyle(Color.inkMuted).lineLimit(1).padding(.horizontal, 4)
            }
            Spacer(minLength: 0)
            HStack {
                if let price = product.price {
                    Text(price).font(.system(size: 15, weight: .heavy)).foregroundStyle(Color.verde900)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 4)
                if product.spotId != nil {
                    Button { Haptic.light(); onAsk() } label: {
                        Text("Preguntar").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                            .lineLimit(1).fixedSize()
                            .padding(.horizontal, 10).frame(height: 28).background(Color.verde900, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4).padding(.bottom, 2)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
        .contentShape(RoundedRectangle(cornerRadius: 18))
        .onTapGesture { onOpen?() }
    }
}

