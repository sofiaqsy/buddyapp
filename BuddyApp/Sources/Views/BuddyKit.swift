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
    /// Ícono de ubicación delante (filtros de ciudad en Comunidad).
    var pin = false
    let action: () -> Void

    var body: some View {
        Button { Haptic.select(); action() } label: {
            HStack(spacing: 5) {
                if pin { LocationPin(size: 13, color: selected ? .white : Color.verde900) }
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
    struct Option: Identifiable, Hashable {
        let id: String; let label: String
        /// Ancho relativo; 1 = igual que los demás (para etiquetas largas).
        var weight: CGFloat = 1
        /// Número naranja (p. ej. reservas por confirmar); 0 = nada.
        var badge = 0
    }
    let options: [Option]
    @Binding var selection: String
    var onSelect: (String) -> Void = { _ in }

    var body: some View {
        GeometryReader { geo in
            let total = options.reduce(0) { $0 + $1.weight }
            HStack(spacing: 0) { tabs(unit: geo.size.width / max(total, 1)) }
        }
        .frame(height: 38)
        .padding(4)
        .background(Color.pista, in: Capsule())
    }

    @ViewBuilder private func tabs(unit: CGFloat) -> some View {
            ForEach(options) { o in
                let on = selection == o.id
                Button {
                    Haptic.select()
                    withAnimation(.easeInOut(duration: 0.18)) { selection = o.id }
                    onSelect(o.id)
                } label: {
                    HStack(spacing: 5) {
                        Text(o.label).font(.system(size: 14, weight: on ? .bold : .semibold))
                            .lineLimit(1).minimumScaleFactor(0.85)
                        if o.badge > 0 { ConexionesStyle.badge(o.badge, size: 20) }
                    }
                        .foregroundStyle(on ? Color.verde900 : Color.inkMuted)
                        .frame(width: unit * o.weight).frame(height: 38)
                        .background { if on { Capsule().fill(Color.white).shadow(color: .black.opacity(0.08), radius: 1.5, y: 1) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(o.badge > 0 ? "\(o.label), \(o.badge) por responder" : o.label)
                .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            }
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

    /// Tras editar «Cómo llegar»: la próxima lectura trae lo nuevo.
    func forget(_ spotId: String) { asked.remove(spotId); info[spotId] = nil }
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


// MARK: - Compartir (lugar y negocio) · canvas «Compartir · 1–4» y «Compartir negocio · 1–4» (Keyla, 4 Dic 2026)
//
// UNA hoja para los dos: la ficha del lugar turístico y la del negocio arman un
// ShareTarget y abren CompartirSheet. El enlace va a www.buddyapp.biz (buddy-admin),
// que sirve la página web sin la app y la vista previa que ve el chat.

struct ShareTarget: Identifiable {
    enum Kind { case lugar, negocio, producto, publicacion }
    let kind: Kind
    /// Lugar o negocio: el spot. Producto: el spot del negocio. Publicación: el journey.
    let spotId: String
    /// Lugar, negocio o producto; en una publicación, el nombre de quien la publicó.
    let name: String
    /// «LUGAR TURÍSTICO · NATURALEZA» / «PRODUCTOS LOCALES · VILLA RICA».
    let eyebrow: String
    /// Una línea bajo el nombre en la vista previa.
    let subtitle: String
    let coverUrl: String?
    /// Hasta 3 etiquetas para la historia (actividades o productos).
    let tags: [String]
    let photoCredit: String?
    /// Producto: «Desde S/ 12» (la presentación disponible más barata, Keyla 4 Dic 2026).
    var price: String? = nil
    /// Producto: quién lo vende (siempre se muestra).
    var seller: String? = nil
    /// Producto: su id, para el enlace /n/<negocio>/<producto>.
    var productId: String? = nil
    var isService = false
    /// Publicación: la ciudad.
    var city = "Villa Rica"
    var id: String { spotId + (productId ?? "") }

    var path: String {
        switch kind {
        case .lugar: return "l/\(spotId.lowercased())"
        case .negocio: return "n/\(spotId.lowercased())"
        case .producto: return "n/\(spotId.lowercased())/\(productId ?? "")"
        case .publicacion: return "p/\(spotId.lowercased())"
        }
    }
    var url: URL { URL(string: "https://www.buddyapp.biz/\(path)")! }
    var shortLink: String { "BUDDYAPP.BIZ/\(path.prefix(1).uppercased())" }
    var title: String {
        switch kind {
        case .lugar: return "Compartir lugar"
        case .negocio: return "Compartir negocio"
        case .producto: return isService ? "Compartir servicio" : "Compartir producto"
        case .publicacion: return "Compartir publicación"
        }
    }
    var defaultMessage: String {
        switch kind {
        case .lugar: return "Mira este lugar en Villa Rica, ¿vamos?"
        case .negocio: return "Mira este negocio en Villa Rica"
        case .producto: return "Mira esto de Villa Rica: \(name)"
        case .publicacion: return "Mira esta foto de \(name.split(separator: " ").first.map(String.init) ?? name) en Buddy"
        }
    }
    var storyBadge: String {
        switch kind {
        case .lugar: return "LUGAR TURÍSTICO"
        case .negocio: return "NEGOCIO LOCAL"
        case .producto: return isService ? "SERVICIO EN VILLA RICA" : "PRODUCTO DE VILLA RICA"
        case .publicacion: return "PUBLICACIÓN"
        }
    }
    /// El botón blanco de la historia.
    var storyLink: String {
        switch kind {
        case .producto: return isService ? "RESÉRVALO EN BUDDY" : "PÍDELO EN BUDDY"
        case .publicacion: return "VER EN BUDDY"
        default: return shortLink
        }
    }
    var storyFooter: String {
        switch kind {
        case .producto: return "Producto local en Buddy"
        case .publicacion: return "Publicación en Buddy"
        default: return "Descúbrelo en Buddy"
        }
    }
    /// La línea gris bajo las opciones.
    var footnote: String {
        switch kind {
        case .producto: return "Se comparte el \(isService ? "servicio" : "producto"), no una presentación. El precio siempre es el actual del negocio."
        case .publicacion: return "Se comparte con el nombre de \(name.split(separator: " ").first.map(String.init) ?? name). Si la publicación se borra o se hace privada, el enlace deja de funcionar."
        default: return "«Chat» abre WhatsApp, Telegram o Mensajes con la vista previa lista."
        }
    }
    /// La publicación no tiene «Imagen» (canvas «Compartir publicación · 1»).
    var offersImage: Bool { kind != .publicacion }
    var previewTitle: String {
        switch kind {
        case .lugar, .negocio: return "\(name) · Villa Rica"
        default: return name
        }
    }
}

extension ShareTarget {
    /// «Compartir publicación» (canvas, Keyla 4 Dic 2026). Enlace /p/<journey>.
    static func post(_ j: APIJourney, author: String, place: String, photo: String?) -> ShareTarget {
        let text = [j.title, j.description].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: ". ")
        let city = place.isEmpty ? "Villa Rica" : place
        return ShareTarget(kind: .publicacion, spotId: j.id, name: author, eyebrow: "PUBLICACIÓN",
                           subtitle: (text.isEmpty ? "" : String(text.prefix(80)) + "\n") + "\(city) · Publicación en Buddy",
                           coverUrl: photo ?? j.coverUrl, tags: [], photoCredit: nil, city: city)
    }
}

/// Marca de Buddy: la «B» del logo oficial en un cuadro verde (Keyla, 4 Dic 2026).
/// Se usa en la tarjeta de compartir, la historia y la imagen.
struct BuddyMark: View {
    var size: CGFloat = 30
    var inverted = false
    var body: some View {
        Image("BuddyMark").renderingMode(.template).resizable().scaledToFit()
            .foregroundStyle(inverted ? Color.verde900 : .white)
            .padding(size * 0.18)
            .frame(width: size, height: size)
            .background(inverted ? Color.white : Color.verde900, in: RoundedRectangle(cornerRadius: size * 0.3))
            .accessibilityHidden(true)
    }
}

/// Hoja «Compartir» (frame 1).
struct CompartirSheet: View {
    let target: ShareTarget
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var copied = false
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(target.title).font(.system(size: 20, weight: .heavy)).foregroundStyle(Color.verde900)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).foregroundStyle(Color.verde900)
                        .frame(width: 36, height: 36).background(Color(hex: "F2F1EC"), in: Circle())
                }
                .buttonStyle(.plain).accessibilityLabel("Cerrar")
            }
            preview
            VStack(alignment: .leading, spacing: 6) {
                (Text("Mensaje ").font(.system(size: 13, weight: .bold))
                 + Text("(puedes cambiarlo)").font(.system(size: 13, weight: .medium)).foregroundColor(Color.inkMuted))
                    .foregroundStyle(Color.verde900)
                TextField(target.defaultMessage, text: $message)
                    .font(.system(size: 14)).foregroundStyle(Color.verde900)
                    .padding(.horizontal, 14).frame(height: 46)
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(hex: "DAD8CF")))
                    .accessibilityLabel("Mensaje")
            }
            HStack(spacing: 4) {
                action("Chat", system: "bubble.left", bg: "E3F0E6", fg: "1F6A41") { shareLink() }
                action("Historia", system: "rectangle.portrait", bg: "FBE7DA", fg: "A8521F") { Task { await shareImage(story: true) } }
                if target.offersImage {
                    action("Imagen", system: "photo", bg: "E3ECE4", fg: "243A30") { Task { await shareImage(story: false) } }
                }
                action(copied ? "Copiado" : "Copiar", system: copied ? "checkmark" : "link", bg: "F2F1EC", fg: "243A30") { copy() }
                action("Más", system: "ellipsis", bg: "F2F1EC", fg: "243A30") { shareLink() }
            }
            .disabled(working)
            Text(target.footnote)
                .font(.system(size: 12)).foregroundStyle(Color.inkMuted)
                .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        }
        .tracksScreen(.share)
        .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 12)
        .background(Color.white)
        .onAppear { if message.isEmpty { message = target.defaultMessage } }
        .presentationDetents([.height(560)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
    }

    private var preview: some View {
        VStack(spacing: 0) {
            Color(hex: "E3ECE4")
                .overlay(CachedImage(urlString: target.coverUrl ?? "") { img in img.resizable().scaledToFill() } placeholder: { Color(hex: "E3ECE4") })
                .frame(height: 150).clipped()
                .accessibilityLabel("Vista previa: \(target.name)")
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.previewTitle).font(.system(size: 15, weight: .heavy)).foregroundStyle(Color.verde900).lineLimit(1)
                    if let p = target.price {
                        Text(p).font(.system(size: 14, weight: .heavy)).foregroundStyle(Color(hex: "2F7A4F"))
                    }
                    Text(target.subtitle).font(.system(size: 12)).foregroundStyle(Color.inkMuted).lineLimit(2)
                    if let seller = target.seller {
                        Text("Lo vende \(seller) · Villa Rica").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.verde900).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                BuddyMark(size: 30)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
        }
        .background(Color(hex: "F2F1EC"))
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    private func action(_ label: String, system: String, bg: String, fg: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 6) {
                Image(systemName: system).font(.system(size: 21, weight: .semibold)).foregroundStyle(Color(hex: fg))
                    .frame(width: 56, height: 56).background(Color(hex: bg), in: Circle())
                Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.verde900)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var text: String { message.trimmingCharacters(in: .whitespaces).isEmpty ? target.defaultMessage : message }

    private func shareLink() { presentShare([ShareMessage(text: text, url: target.url)]) }

    private func copy() {
        UIPasteboard.general.string = "\(text) \(target.url.absoluteString)"
        Haptic.select(); copied = true
        Telemetry.used(.share)
        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
    }

    /// Historia 1080×1920 (frame 3) o imagen 1200×630 (la vista previa).
    @MainActor private func shareImage(story: Bool) async {
        working = true; defer { working = false }
        var photo: UIImage?
        if let s = target.coverUrl, let u = URL(string: s) { photo = await ImageCache.shared.load(u) }
        let r = ImageRenderer(content: story ? AnyView(ShareStoryCard(target: target, photo: photo))
                                             : AnyView(SharePreviewCard(target: target, photo: photo)))
        r.scale = 3
        guard let img = r.uiImage else { return }
        presentShare(story ? [img] : [img, ShareMessage(text: text, url: target.url)])
    }

    private func presentShare(_ items: [Any]) {
        Telemetry.used(.share)
        guard let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController else { return }
        var top = root; while let p = top.presentedViewController { top = p }
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = top.view
        top.present(vc, animated: true)
    }
}

/// Texto + enlace para el menú de compartir: el enlace va como URL para que el chat arme la vista previa.
final class ShareMessage: NSObject, UIActivityItemSource {
    let text: String, url: URL
    init(text: String, url: URL) { self.text = text; self.url = url }
    func activityViewControllerPlaceholderItem(_ c: UIActivityViewController) -> Any { url }
    func activityViewController(_ c: UIActivityViewController, itemForActivityType t: UIActivity.ActivityType?) -> Any? {
        t == .copyToPasteboard ? "\(text) \(url.absoluteString)" : "\(text)\n\(url.absoluteString)"
    }
}

/// Historia 9:16 (frame 3). Se dibuja a 360×640 pt × 3 = 1080×1920 px.
struct ShareStoryCard: View {
    let target: ShareTarget
    let photo: UIImage?
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color(hex: "0E1A14")
            if let photo { Image(uiImage: photo).resizable().scaledToFill().frame(width: 360, height: 640).clipped() }
            LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0), .init(color: .clear, location: 0.22),
                                   .init(color: .clear, location: 0.45), .init(color: Color(hex: "0C1611").opacity(0.85), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 13) {
                Text(target.storyBadge).font(.system(size: 10, weight: .heavy)).tracking(1).foregroundStyle(.white)
                    .padding(.horizontal, 11).frame(height: 26).background(Color(hex: "2F7A4F"), in: Capsule())
                Text(target.name).font(.system(size: 40, weight: .heavy)).tracking(-1.2).foregroundStyle(.white)
                    .lineLimit(3).minimumScaleFactor(0.6)
                if let p = target.price {
                    Text(p).font(.system(size: 20, weight: .heavy)).foregroundStyle(Color.verde900)
                        .padding(.horizontal, 14).frame(height: 40).background(Color.white, in: Capsule())
                }
                if let seller = target.seller {
                    Label(seller, systemImage: "storefront").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                } else {
                    Label(target.kind == .publicacion ? target.city : "Villa Rica, Oxapampa", systemImage: "mappin")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                }
                if !target.tags.isEmpty {
                    HStack(spacing: 7) {
                        ForEach(Array(target.tags.prefix(3)), id: \.self) { t in
                            Text(t).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                                .padding(.horizontal, 11).frame(height: 28)
                                .background(Color.white.opacity(0.2), in: Capsule())
                                .overlay(Capsule().stroke(Color.white.opacity(0.4)))
                        }
                    }
                }
                Label(target.storyLink, systemImage: "link").font(.system(size: 13, weight: .heavy)).tracking(0.4)
                    .foregroundStyle(Color.verde900).padding(.horizontal, 16).frame(height: 42)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: .infinity)
                HStack {
                    HStack(spacing: 8) { BuddyMark(size: 22, inverted: true); Text(target.storyFooter).font(.system(size: 12, weight: .bold)) }
                    Spacer()
                    if let c = target.photoCredit { Text("Foto: \(c)").font(.system(size: 10)).opacity(0.75) }
                }
                .foregroundStyle(.white).padding(.top, 14)
            }
            .padding(.horizontal, 20).padding(.bottom, 30)
        }
        .frame(width: 360, height: 640)
        .environment(\.colorScheme, .light)
    }
}

/// Imagen 1200×630 (canvas «Imagen de vista previa»). 400×210 pt × 3.
struct SharePreviewCard: View {
    let target: ShareTarget
    let photo: UIImage?
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.verde900
            if let photo { Image(uiImage: photo).resizable().scaledToFill().frame(width: 400, height: 210).clipped() }
            LinearGradient(colors: [.clear, Color(hex: "0C1611").opacity(0.85)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 5) {
                Text(target.eyebrow).font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(Color(hex: "F3C9A8"))
                Text(target.name).font(.system(size: 28, weight: .heavy)).tracking(-0.8).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.6)
                if let p = target.price { Text(p).font(.system(size: 15, weight: .heavy)).foregroundStyle(.white) }
                Text(target.seller.map { "Lo vende \($0)" } ?? "\(target.kind == .publicacion ? target.city : "Villa Rica, Oxapampa") · Perú")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
            }
            .padding(18)
            HStack(spacing: 6) { BuddyMark(size: 22, inverted: true); Text("Buddy").font(.system(size: 13, weight: .heavy)).foregroundStyle(.white) }
                .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 400, height: 210)
    }
}
