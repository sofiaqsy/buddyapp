import SwiftUI
import CoreLocation

// Estados (diseño «Estados: comparte tu día con un producto de Buddy», Keyla 12 Dic 2026).
// Un estado muestra tu día real con un producto de Buddy (obligatorio) y dura 24 h.
// Orden: primero quienes usan algo que consigues en menos de 1 hora (aro naranja +
// minutos en verde), una línea, y luego los que son por envío (aro gris).
// Piezas de siempre: CachedImage, CircleBackButton, photoCapture, BuddyIcon,
// SavedProduct (copia corta del producto) y SavedProductDetailLoader para abrirlo.

// MARK: - Modelo y API

struct StatusItem: Decodable, Identifiable, Hashable {
    let id: String
    let travelerId: String
    let photoUrl: String
    let text: String?
    let placeName: String?
    let createdAt: String
    let minutes: Int?
    let near: Bool
    let product: SavedProduct
    /// Vistas y corazones (Keyla, 14 Dic 2026, como IG): `liked` es tuyo; los conteos solo en tus estados.
    var liked: Bool? = nil
    var viewCount: Int? = nil
    var likeCount: Int? = nil
    var openCount: Int? = nil
}

/// Quién vio tu estado (solo para ti).
struct StatusViewer: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let avatarUrl: String?
    let liked: Bool
    let viewedAt: String?
    var openedAt: String? = nil
}
struct StatusViewersResponse: Decodable {
    let viewCount: Int
    let likeCount: Int
    var openCount: Int? = nil
    let viewers: [StatusViewer]
}

struct StatusGroup: Decodable, Identifiable, Hashable {
    struct Traveler: Decodable, Hashable { let id: String; let name: String; let avatarUrl: String? }
    let traveler: Traveler
    let statuses: [StatusItem]
    let near: Bool
    let minutes: Int?
    var id: String { traveler.id }
}

extension APIClient {
    private static func whereQuery() -> String {
        guard let c = LocationService.current?.userLocation?.coordinate else { return "" }
        return "?lat=\(c.latitude)&lng=\(c.longitude)"
    }

    func fetchStatuses() async throws -> [StatusGroup] {
        struct R: Decodable { let items: [StatusGroup] }
        let r: R = try await request(path: "/statuses" + Self.whereQuery())
        return r.items
    }

    func fetchTravelerStatus(_ travelerId: String) async throws -> StatusGroup? {
        struct R: Decodable { let group: StatusGroup? }
        let r: R = try await request(path: "/statuses/traveler/\(travelerId)" + Self.whereQuery())
        return r.group
    }

    func markStatusViewed(_ id: String) async {
        struct Ok: Decodable { let ok: Bool? }
        let _: Ok? = try? await request(path: "/statuses/\(id)/view", method: "POST")
    }

    func markStatusOpened(_ id: String) async {
        struct Ok: Decodable { let ok: Bool? }
        let _: Ok? = try? await request(path: "/statuses/\(id)/open", method: "POST")
    }

    func setStatusLike(_ id: String, liked: Bool) async throws {
        struct Ok: Decodable { let liked: Bool }
        let _: Ok = try await request(path: "/statuses/\(id)/like", method: "PUT", body: ["liked": liked])
    }

    func fetchStatusViewers(_ id: String) async throws -> StatusViewersResponse {
        try await request(path: "/statuses/\(id)/viewers")
    }

    func deleteStatus(_ id: String) async throws {
        struct Ok: Decodable { let deleted: Bool }
        let _: Ok = try await request(path: "/statuses/\(id)", method: "DELETE")
    }

    func createStatus(photo: Data, text: String?, product: SavedProduct, placeName: String?) async throws {
        var p: [String: Any] = ["productId": product.productId, "name": product.name]
        if let v = product.spotId { p["spotId"] = v }
        if let v = product.price { p["price"] = v }
        if let v = product.imageUrl { p["imageUrl"] = v }
        if let v = product.businessName { p["businessName"] = v }
        var json: [String: Any] = ["product": p]
        if let text, !text.isEmpty { json["text"] = text }
        if let placeName { json["placeName"] = placeName }
        let jsonData = try JSONSerialization.data(withJSONObject: json)

        let boundary = "BuddyBoundary.\(UUID().uuidString)"
        var body = Data()
        body.appendMultipart(boundary: boundary, name: "photo", filename: "estado.jpg", mime: "image/jpeg", data: photo)
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"data\"\r\n\r\n")
        body.append(jsonData)
        body.append("\r\n--\(boundary)--\r\n")

        guard let url = URL(string: baseURL + "/statuses") else { throw APIError.invalidURL }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(TravelerService.shared.token ?? anonKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = body
        let (data, response) = try await APIClient.session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw APIError.unknown }
        guard (200..<300).contains(http.statusCode) else {
            struct E: Decodable { let message: String? }
            let msg = (try? JSONDecoder().decode(E.self, from: data))?.message
            Telemetry.used(.publishStatus, ok: false)
            throw APIError.server(http.statusCode, msg ?? "No pudimos publicar tu estado")
        }
        Telemetry.used(.publishStatus)
    }
}

@MainActor final class StatusStore: ObservableObject {
    static let shared = StatusStore()
    @Published private(set) var groups: [StatusGroup] = []
    @Published private(set) var loaded = false
    /// Estados ya vistos en este teléfono: el anillo pasa a gris (Keyla, 12 Dic 2026).
    @Published private(set) var seen: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "statusSeen") ?? [])

    func markSeen(_ id: String) {
        guard !seen.contains(id) else { return }
        seen.insert(id)
        UserDefaults.standard.set(Array(seen.suffix(500)), forKey: "statusSeen")
    }

    func allSeen(_ g: StatusGroup) -> Bool { g.statuses.allSatisfy { seen.contains($0.id) } }

    var mine: StatusGroup? {
        guard let me = Session.travelerId?.lowercased() else { return nil }
        return groups.first { $0.traveler.id.lowercased() == me }
    }
    /// Los demás, en el orden del servidor (cerca primero).
    var others: [StatusGroup] {
        let me = Session.travelerId?.lowercased()
        return groups.filter { $0.traveler.id.lowercased() != me }
    }

    func load() async {
        if let g = try? await APIClient.shared.fetchStatuses() { groups = g }
        loaded = true
    }
}

// MARK: - Comunidad · fila de estados

/// Un avatar redondo con aro: naranja si consigues el producto en menos de 1 hora,
/// gris si es por envío. Sirve en la fila, en el visor y en el perfil.
struct StatusAvatar: View {
    let url: String?
    let name: String
    var size: CGFloat = 60
    var ring: Color? = nil

    var body: some View {
        CachedImage(urlString: url) { img in img.resizable().scaledToFill() } placeholder: {
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(Color.brand)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paleSage)
        }
        .frame(width: size, height: size).clipShape(Circle())
        .padding(ring == nil ? 0 : 3)
        .overlay { if let ring { Circle().strokeBorder(ring, lineWidth: 2.5) } }
    }
}

struct StatusRailView: View {
    /// Tu foto (Comunidad la conoce por la sesión); sin ella, tu inicial.
    var avatarUrl: String? = nil
    @ObservedObject private var store = StatusStore.shared
    @ObservedObject private var accounts = AccountStore.shared
    @State private var viewing: ViewerStart?
    @State private var creating = false
    struct ViewerStart: Identifiable { let id = UUID(); let groups: [StatusGroup]; let index: Int }

    private var near: [StatusGroup] { store.others.filter(\.near) }
    private var far: [StatusGroup] { store.others.filter { !$0.near } }

    var body: some View {
        // Como negocio sin estados de otros, la fila quedaría vacía: no se muestra.
        Group { if accounts.active != nil && store.others.isEmpty { Color.clear.frame(height: 0) } else { rail } }
            .task { if !store.loaded { await store.load() } }
    }

    private var rail: some View {
        // Comunidad ordenada (Keyla, 12 Dic 2026): fila propia, sin título ni texto del
        // orden; una línea la separa de los filtros y las publicaciones.
        VStack(alignment: .leading, spacing: 16) {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    // Solo viajeros publican estados (Keyla, 12 Dic 2026): como negocio no.
                    if accounts.active == nil { mineCell }
                    ForEach(near) { g in cell(g, list: near + far) }
                    ForEach(far) { g in cell(g, list: near + far) }
                    // Solo tu estado: el espacio vacío invita a compartir.
                    if store.others.isEmpty && accounts.active == nil {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Aún no hay estados cerca").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                        }
                        .frame(width: 230, alignment: .leading).padding(.top, 20)
                    }
                }
                .padding(.horizontal, Spacing.edge)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.top, 14)
        .fullScreenCover(item: $viewing) { v in StatusViewerView(groups: v.groups, startGroup: v.index) }
        .addStatusFlow(isPresented: $creating)
    }

    /// «Tu estado»: con estado activo, la foto lo abre; el «+» siempre crea uno nuevo.
    private var mineCell: some View {
        let mine = store.mine
        let user = mine?.traveler
        return Button {
            Haptic.light()
            // Al terminar tu estado sigue solo con el de la siguiente persona (Keyla, 13 Dic 2026).
            if let mine { viewing = ViewerStart(groups: [mine] + near + far, index: 0) }
            else if Session.isVerified { creating = true }
        } label: {
            VStack(spacing: 6) {
                StatusAvatar(url: user?.avatarUrl ?? avatarUrl, name: user?.name ?? "Tú", size: 60,
                             ring: mine.map { store.allSeen($0) ? Color.inkMuted.opacity(0.5) : Color.terracotta })
                    .overlay(alignment: .bottomTrailing) {
                        // El «+» siempre agrega un estado nuevo, aunque ya tengas uno (Keyla, 12 Dic 2026).
                        Button { Haptic.light(); if Session.isVerified { creating = true } } label: {
                            Image(systemName: "plus").font(.system(size: 12, weight: .heavy)).foregroundStyle(.white)
                                .frame(width: 22, height: 22).background(Color.verde900, in: Circle())
                                .overlay(Circle().stroke(Color.lienzo, lineWidth: 2))
                                .padding(8).contentShape(Rectangle()).padding(-8)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Agregar un estado")
                    }
                // «Tú · Hace 2 h», una sola vez y primero (13 Dic 2026).
                Text(mine == nil ? "Tu estado" : "Tú").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.verde900)
                if let last = mine?.statuses.compactMap({ StatusViewerView.date($0.createdAt) }).max() {
                    Text(BuddyFormat.timeAgo(last).prefix(1).uppercased() + BuddyFormat.timeAgo(last).dropFirst()).font(.system(size: 11)).foregroundStyle(Color.inkMuted)
                }
            }
            .frame(width: 70)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mine == nil ? "Crear tu estado" : "Ver tu estado")
    }

    private func cell(_ g: StatusGroup, list: [StatusGroup]) -> some View {
        Button {
            Haptic.light()
            viewing = ViewerStart(groups: list, index: list.firstIndex(of: g) ?? 0)
        } label: {
            VStack(spacing: 4) {
                StatusAvatar(url: g.traveler.avatarUrl, name: g.traveler.name, size: 60,
                             ring: store.allSeen(g) ? Color.inkMuted.opacity(0.5) : Color.terracotta)
                Text(g.traveler.name.split(separator: " ").first.map(String.init) ?? g.traveler.name)
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.verde900).lineLimit(1)
                Text(g.near ? (g.minutes.map { "\($0) min" } ?? "Cerca") : "Envío")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(g.near ? Color.success : Color.inkMuted)
            }
            .frame(width: 70)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Estado de \(g.traveler.name), \(g.near ? (g.minutes.map { "a \($0) minutos" } ?? "cerca") : "por envío")")
    }
}

// MARK: - Visor

struct StatusViewerView: View {
    let groups: [StatusGroup]
    @State var startGroup: Int
    @Environment(\.dismiss) private var dismiss
    @State private var item = 0
    @State private var openProduct: SavedProduct?
    @State private var orderProduct: SavedProduct?
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var openProfile = false
    /// Corazones puestos o quitados aquí (el servidor responde después).
    @State private var likes: [String: Bool] = [:]
    @State private var heartPop = false
    @State private var showViewers = false
    @State private var creating = false
    /// Como Instagram: cada estado dura unos segundos y pasa solo al siguiente (Keyla, 12 Dic 2026).
    static let seconds: Double = 6
    @State private var progress: Double = 0
    @State private var holding = false

    private var group: StatusGroup { groups[min(startGroup, groups.count - 1)] }
    private var status: StatusItem { group.statuses[min(item, group.statuses.count - 1)] }
    private var isMine: Bool { group.traveler.id.lowercased() == Session.travelerId?.lowercased() }
    /// El estado es sobre un negocio o lugar turístico, no un producto.
    private var isPlace: Bool { status.product.productId.hasPrefix("spot:") }
    /// El tiempo se detiene mientras se mantiene presionado o hay algo abierto encima.
    private var paused: Bool { holding || openProduct != nil || orderProduct != nil || confirmDelete || deleting || openProfile || showViewers || creating }

    var body: some View {
        Group {
            if isMine { ownLayout } else { othersLayout }
        }
        .tracksScreen(.statusView)
        .statusBarHidden()
        .task(id: "\(startGroup)-\(item)") {
            progress = 0
            StatusStore.shared.markSeen(status.id)
            // Se guarda que lo viste: el dueño lo ve en «Actividad» (Keyla, 14 Dic 2026).
            if !isMine { let id = status.id; Task { await APIClient.shared.markStatusViewed(id) } }
            // El lugar del estado, cargado mientras se mira: «Ver» lo abre al instante (Keyla, 13 Dic 2026).
            if isPlace, let spot = status.product.spotId,
               let card = SpotsStore.shared.spots.first(where: { $0.id.lowercased() == spot.lowercased() })
                ?? SavedProductDetailLoader.minimalCard(id: spot, name: status.product.name) {
                Task {
                    if HomeRowsView.touristCategories.contains(HomeRowsView.categoryName(card)) {
                        await TouristPlaceView.prefetch(card)
                    } else {
                        await BusinessPageView.prefetch(card)
                    }
                }
            }
            let tick = 0.05
            while !Task.isCancelled && progress < 1 {
                try? await Task.sleep(for: .seconds(tick))
                if paused { continue }
                progress = min(1, progress + tick / Self.seconds)
            }
            if !Task.isCancelled && progress >= 1 { step(1) }
        }
        .gesture(DragGesture(minimumDistance: 30).onEnded { v in if v.translation.height > 100 { dismiss() } })
        .fullScreenCover(item: $openProduct) { p in
            NavigationStack {
                if p.productId.hasPrefix("spot:"), let spot = p.spotId {
                    PlaceDestination(card: SpotsStore.shared.spots.first { $0.id.lowercased() == spot }
                                     ?? SavedProductDetailLoader.minimalCard(id: spot, name: p.name)!)
                } else {
                    SavedProductDetailLoader(saved: p)
                }
            }
        }
        .fullScreenCover(isPresented: $openProfile) {
            NavigationStack {
                TravelerProfileView(travelerId: group.traveler.id, previewName: group.traveler.name,
                                    previewAvatarUrl: group.traveler.avatarUrl)
                    // Su propio botón «Atrás» cierra esta pantalla; solo hay que mostrar la barra.
                    .toolbar(.visible, for: .navigationBar)
            }
        }
        .sheet(isPresented: $showViewers) {
            StatusViewersSheet(statusId: status.id, productName: status.product.name)
                .presentationDetents([.height(560), .large])
                .presentationCornerRadius(28)
        }
        .fullScreenCover(item: $orderProduct) { p in
            NavigationStack { SavedProductDetailLoader(saved: p, autoOrder: true) }
        }
        .confirmationDialog("¿Borrar este estado?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Borrar estado", role: .destructive) { Task { await remove() } }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("Se quita de tu perfil y de Comunidad.") }
    }

    /// Estado de otra persona: «Visor · Nombre en barra».
    private var othersLayout: some View {
        ZStack {
            // «Visor · Nombre en barra» (Keyla, 13 Dic 2026): la misma foto desenfocada de fondo,
            // sin barras negras, y la foto 3:4 al centro.
            Color(red: 0.05, green: 0.08, blue: 0.06).ignoresSafeArea()
            Color.clear
                .overlay {
                    CachedImage(urlString: status.photoUrl) { img in img.resizable().scaledToFill() } placeholder: { Color.clear }
                        .blur(radius: 28).brightness(-0.25)
                }
                .clipped().ignoresSafeArea()
            GeometryReader { geo in
                Color.clear
                    .frame(width: geo.size.width, height: geo.size.width * 4 / 3)
                    .overlay {
                        CachedImage(urlString: status.photoUrl) { img in img.resizable().scaledToFill() } placeholder: { ProgressView().tint(.white) }
                    }
                    .clipped()
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
            .ignoresSafeArea()
            // Tocar a la izquierda vuelve, a la derecha avanza.
            HStack(spacing: 0) {
                Color.clear.contentShape(Rectangle()).onTapGesture { step(-1) }
                Color.clear.contentShape(Rectangle()).onTapGesture { step(1) }
            }
            // Mantener presionado pausa, como en Instagram.
            .onLongPressGesture(minimumDuration: 0.25, perform: {}, onPressingChanged: { holding = $0 })
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 170)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 260)
            }
            .ignoresSafeArea().allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 12) {
                header
                Spacer()
                if let t = status.text, !t.isEmpty {
                    Text(t).font(.system(size: 20, weight: .heavy)).foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.4), radius: 4)
                }
                productBar
                if isPlace {
                    HStack { Spacer(); heartButton }.padding(.top, 4)
                } else {
                    replyRow
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 8)
        }
    }

    /// Tu estado: la foto es una tarjeta redondeada y abajo, en negro, «Actividad» y
    /// «Nuevo estado», sin tapar la foto (diseño «Visor · Tu estado», Keyla 14 Dic 2026).
    private var ownLayout: some View {
        VStack(spacing: 0) {
            ZStack {
                Color(red: 0.10, green: 0.12, blue: 0.11)
                Color.clear.overlay {
                    CachedImage(urlString: status.photoUrl) { img in img.resizable().scaledToFill() } placeholder: { ProgressView().tint(.white) }
                }
                .clipped()
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom).frame(height: 130)
                    Spacer()
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.35), location: 0.4),
                                           .init(color: .black.opacity(0.72), location: 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 280)
                }
                .allowsHitTesting(false)
                HStack(spacing: 0) {
                    Color.clear.contentShape(Rectangle()).onTapGesture { step(-1) }
                    Color.clear.contentShape(Rectangle()).onTapGesture { step(1) }
                }
                .onLongPressGesture(minimumDuration: 0.25, perform: {}, onPressingChanged: { holding = $0 })
                VStack(alignment: .leading, spacing: 14) {
                    header
                    Spacer()
                    if let t = status.text, !t.isEmpty {
                        Text(t).font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 5).padding(.horizontal, 4)
                    }
                    productBar
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            HStack {
                Button { showViewers = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "eye").font(.system(size: 17, weight: .semibold))
                        Text("Actividad").font(.system(size: 14.5, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.leading, 12).padding(.trailing, 16).frame(height: 44)
                    .background(.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(activityText)
                Spacer()
                Button { creating = true } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "plus").font(.system(size: 16, weight: .bold))
                        Text("Nuevo estado").font(.system(size: 14.5, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 14).frame(height: 44).contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
        }
        .background(Color.black.ignoresSafeArea())
        .addStatusFlow(isPresented: $creating)
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(group.statuses.indices, id: \.self) { i in
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.35))
                            Capsule().fill(.white.opacity(0.95))
                                .frame(width: geo.size.width * (i < item ? 1 : i == item ? progress : 0))
                        }
                    }
                    .frame(height: 3)
                }
            }
            HStack(spacing: 10) {
                // Foto y nombre abren el perfil de la persona (Keyla, 13 Dic 2026).
                Button { openProfile = true } label: {
                    HStack(spacing: 10) {
                        StatusAvatar(url: group.traveler.avatarUrl, name: group.traveler.name, size: 36)
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                        // Nombre y hora en una sola línea.
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(isMine ? "Tu estado" : group.traveler.name).font(.system(size: 15, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                            Text(Self.shortAgo(Self.date(status.createdAt)))
                                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ver perfil de \(group.traveler.name)")
                Spacer()
                if isMine {
                    Menu {
                        Button("Borrar estado", role: .destructive) { confirmDelete = true }
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 42, height: 42).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Más opciones").disabled(deleting)
                }
                Button { dismiss() } label: {
                    BuddyIcon(name: .cerrar, size: 18, color: .white, duotone: false)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Cerrar")
            }
        }
        .padding(.top, 8)
    }

    /// Barra de vidrio: el producto o lugar del estado y «Ver».
    private var productBar: some View {
        HStack(spacing: 8) {
            Button { openStatusProduct() } label: {
                HStack(spacing: 12) {
                    CachedImage(urlString: status.product.imageUrl) { img in img.resizable().scaledToFill() } placeholder: { Color.arena }
                        .frame(width: 46, height: 46).clipShape(Circle())
                        .padding(2).background(.white, in: Circle())
                        .overlay(Circle().stroke(Color.verde700, lineWidth: 3).padding(-1.5))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(status.product.name).font(.system(size: 16, weight: .heavy)).foregroundStyle(.white).lineLimit(1)
                        HStack(spacing: 5) {
                            // Ícono de la categoría del negocio o lugar, como en el diseño.
                            if let cat = barCategory {
                                CategoryGlyph(category: cat, size: 13, color: Color(red: 0.62, green: 0.83, blue: 0.76),
                                              seedColor: Color(red: 0.62, green: 0.83, blue: 0.76), duotone: false)
                            }
                            Text(barSubtitle).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { openStatusProduct() } label: {
                HStack(spacing: 3) {
                    Text("Ver").font(.system(size: 14.5, weight: .bold))
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(Color.verde700)
                .padding(.leading, 20).padding(.trailing, 13).frame(height: 48)
                .background(.white, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPlace ? "Ver lugar" : "Ver producto")
        }
        .padding(.leading, 8).padding(.trailing, 6)
        .frame(height: 68)
        .background(.ultraThinMaterial.opacity(0.9), in: Capsule())
        .background(Color(red: 0.08, green: 0.12, blue: 0.10).opacity(0.55), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }

    private var barCategory: String? {
        guard let id = status.product.spotId?.lowercased() else { return nil }
        return SpotsStore.shared.spots.first { $0.id.lowercased() == id }.map { HomeRowsView.categoryName($0) }
    }

    private var barSubtitle: String {
        let dist = status.near ? (status.minutes.map { "a \($0) min" } ?? "Cerca") : "Envío"
        let who = status.product.businessName ?? status.placeName
        return [who, dist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// «Responder a …»: abre el chat del producto, como «Pedir por chat».
    private var replyRow: some View {
        Button { orderProduct = status.product } label: {
            HStack(spacing: 10) {
                Text("Responder a \(group.traveler.name.split(separator: " ").first.map(String.init) ?? group.traveler.name)…")
                    .font(.system(size: 14)).foregroundStyle(.white.opacity(0.8))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).frame(height: 48)
                    .overlay(Capsule().stroke(.white.opacity(0.55), lineWidth: 1.5))
            }
        }
        .buttonStyle(.plain)
        // Como IG: campo, corazón y enviar.
        .modifier(TrailingHeart(heart: heartButton, send: Button { orderProduct = status.product } label: {
            Image(systemName: "paperplane").font(.system(size: 22)).foregroundStyle(.white)
                .frame(width: 44, height: 48).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Enviar mensaje")))
        .padding(.top, 4)
    }

    /// Abre el producto o lugar y, si no es tuyo, se guarda para tu «Actividad».
    private func openStatusProduct() {
        openProduct = status.product
        if !isMine { let id = status.id; Task { await APIClient.shared.markStatusOpened(id) } }
    }

    private var isLiked: Bool { likes[status.id] ?? status.liked ?? false }

    /// Corazón como en IG: tocar pone o quita (Keyla, 14 Dic 2026).
    private var heartButton: some View {
        Button {
            let id = status.id; let on = !isLiked
            likes[id] = on
            if on { Haptic.light(); heartPop = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { heartPop = false } }
            Task {
                do { try await APIClient.shared.setStatusLike(id, liked: on) } catch { likes[id] = !on }
            }
        } label: {
            Image(systemName: isLiked ? "heart.fill" : "heart")
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(isLiked ? Color(hex: "E07A45") : .white)
                .scaleEffect(heartPop ? 1.25 : 1)
                .animation(.spring(duration: 0.25, bounce: 0.5), value: heartPop)
                .frame(width: 48, height: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isLiked ? "Quitar me gusta" : "Me gusta")
    }

    /// Tu estado: «Actividad» abajo a la izquierda, con quién lo vio (como IG).
    private var activityButton: some View {
        Button { showViewers = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "eye").font(.system(size: 17, weight: .semibold))
                Text(activityText).font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).frame(height: 44)
            .background(.black.opacity(0.35), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
        .accessibilityLabel("Actividad: \(activityText)")
    }

    private var activityText: String {
        let v = status.viewCount ?? 0
        guard v > 0 else { return "Actividad" }
        let l = status.likeCount ?? 0
        return l > 0 ? "\(v) \(v == 1 ? "vista" : "vistas") · \(l) ♥" : "\(v) \(v == 1 ? "vista" : "vistas")"
    }

    /// «16 h», «5 min», «2 d».
    static func shortAgo(_ d: Date?) -> String {
        guard let d else { return "" }
        let m = max(0, Int(Date().timeIntervalSince(d) / 60))
        if m < 60 { return "\(max(1, m)) min" }
        if m < 1440 { return "\(m / 60) h" }
        return "\(m / 1440) d"
    }

    private func step(_ d: Int) {
        let next = item + d
        if next >= 0 && next < group.statuses.count { item = next; return }
        let g = startGroup + d
        if g >= 0 && g < groups.count { startGroup = g; item = d > 0 ? 0 : groups[g].statuses.count - 1 }
        else if d > 0 { dismiss() }
    }

    private func remove() async {
        deleting = true
        do { try await APIClient.shared.deleteStatus(status.id); await StatusStore.shared.load(); dismiss() }
        catch { deleting = false }
    }

    static func date(_ iso: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    }
}

// MARK: - Crear

struct StatusCreateView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var photo: Data?
    @State private var text = ""
    @State private var product: SavedProduct?
    @State private var capture: Bool

    /// Con [photo] ya elegida (la cámara se abrió directo desde el «+»), no se vuelve a abrir.
    init(photo: Data? = nil) {
        _photo = State(initialValue: photo)
        _capture = State(initialValue: photo == nil)
    }
    @State private var picking = false
    @State private var publishing = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                CircleBackButton { dismiss() }
                Spacer()
                Text("Nuevo estado").font(.system(size: 17, weight: .heavy)).foregroundStyle(Color.verde900)
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            .padding(.horizontal, Spacing.edge).padding(.top, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    photoBox
                    TextField("Agrega detalles (opcional)", text: $text, axis: .vertical)
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.verde900)
                        .lineLimit(1...3)
                        .padding(14).background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                        .onChange(of: text) { _, v in if v.count > 140 { text = String(v.prefix(140)) } }
                    productBox
                    if let error {
                        Text(error).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.terracotta)
                    }
                }
                .padding(.horizontal, Spacing.edge).padding(.top, 16)
            }

            VStack(spacing: 8) {
                Text("Se ve 24 horas en tu perfil y en Comunidad.")
                    .font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                Button { Task { await publish() } } label: {
                    Group {
                        if publishing { ProgressView().tint(.white) }
                        else { Text("Publicar estado").font(.system(size: 16, weight: .bold)) }
                    }
                    .foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 52)
                    .background(canPublish ? Color.verde900 : Color.verde900.opacity(0.35), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canPublish || publishing)
            }
            .padding(.horizontal, Spacing.edge).padding(.vertical, 12)
        }
        .tracksScreen(.statusCreate)
        .background(Color.lienzo.ignoresSafeArea())
        .photoCapture(isPresented: $capture, maxCount: 1) { datas in if let d = datas.first { photo = d } }
        .sheet(isPresented: $picking) { StatusProductPicker { product = $0 } }
    }

    private var canPublish: Bool { photo != nil && product != nil }

    private var photoBox: some View {
        Button { capture = true } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 20).fill(Color.arena)
                if let photo, let img = UIImage(data: photo) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    VStack(spacing: 8) {
                        BuddyIcon(name: .fotos, size: 28, duotone: false)
                        Text("Elige una foto de tu día").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                    }
                }
            }
            .frame(height: 360).frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(photo == nil ? "Elegir foto" : "Cambiar foto")
    }

    private var productBox: some View {
        Button { picking = true } label: {
            HStack(spacing: 12) {
                if let product {
                    CachedImage(urlString: product.imageUrl) { img in img.resizable().scaledToFill() } placeholder: { Color.arena }
                        .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 10))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(product == nil ? "PRODUCTO O LUGAR" : product!.productId.hasPrefix("spot:") ? "LUGAR" : "PRODUCTO QUE USAS").font(.system(size: 11, weight: .heavy)).tracking(0.8).foregroundStyle(Color.inkMuted)
                    Text(product.map { [$0.name, $0.businessName].compactMap { $0 }.joined(separator: " · ") } ?? "Elige un producto o lugar (obligatorio)")
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900).lineLimit(2)
                }
                Spacer(minLength: 0)
                Text(product == nil ? "Elegir" : "Cambiar").font(.system(size: 14, weight: .bold)).foregroundStyle(Color.terracotta)
            }
            .padding(14).background(Color.white, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }

    private func publish() async {
        guard let photo, let product else { return }
        publishing = true; error = nil
        let jpeg = UIImage(data: photo)?.jpegData(compressionQuality: 0.8) ?? photo
        do {
            try await APIClient.shared.createStatus(photo: jpeg, text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                                    product: product, placeName: LocationService.current?.currentCity)
            await StatusStore.shared.load()
            dismiss()
        } catch {
            self.error = (error as? APIError).map { "\($0.localizedDescription)" } ?? "No pudimos publicar tu estado. Intenta de nuevo."
            publishing = false
        }
    }
}

// MARK: - Elegir producto (paso obligatorio)

struct StatusProductPicker: View {
    let onPick: (SavedProduct) -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var saved = SavedProductsStore.shared
    @State private var all: [Choice] = []
    @State private var orders: [Choice] = []
    @State private var loading = true
    @State private var selected: SavedProduct?

    struct Choice: Identifiable, Hashable {
        let product: SavedProduct; let minutes: Int?
        /// Negocio o lugar turístico elegido en vez de un producto (Keyla, 12 Dic 2026).
        var place: APIPlaceCard? = nil
        var id: String { product.productId }
    }
    @State private var query = ""
    @State private var places: [Choice] = []

    private var list: [Choice] {
        let q = Self.fold(query)
        if !q.isEmpty {
            // Buscador: productos, negocios y lugares turísticos, en el teléfono (sin red).
            var seen = Set<String>()
            let pool = (orders + saved.items.map { Choice(product: $0, minutes: minutes($0.spotId)) } + all + places)
                .filter { seen.insert($0.id).inserted }
            let words = q.split(separator: " ").map(String.init)
            return pool.filter { c in
                let text = Self.fold([c.product.name, c.product.businessName, c.place?.category].compactMap { $0 }.joined(separator: " "))
                return words.allSatisfy { text.contains($0) }
            }
        }
        return all
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("PASO OBLIGATORIO").font(.system(size: 11, weight: .heavy)).tracking(0.8).foregroundStyle(Color.terracotta)
                Text("¿Qué producto o lugar?").font(.system(size: 22, weight: .heavy)).foregroundStyle(Color.verde900)
            }
            .padding(.horizontal, Spacing.edge).padding(.top, 22)
            HStack(spacing: 10) {
                BuddyIcon(name: .buscar, size: 18, duotone: false)
                TextField("Busca un producto, negocio o lugar", text: $query)
                    .font(.system(size: 16)).foregroundStyle(Color.verde900)
                    .autocorrectionDisabled().submitLabel(.search)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        BuddyIcon(name: .cerrar, size: 14, duotone: false).frame(width: 32, height: 32)
                    }
                    .accessibilityLabel("Borrar búsqueda")
                }
            }
            .padding(.horizontal, 14).frame(height: 48)
            .background(Color.white, in: Capsule())
            .padding(.horizontal, Spacing.edge).padding(.top, 14)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if loading && list.isEmpty {
                        ProgressView().tint(Color.verde900).frame(maxWidth: .infinity).padding(.top, 40)
                    } else if list.isEmpty {
                        Text(!query.isEmpty ? "No encontramos «\(query)»." : "No hay productos todavía.")
                            .font(.system(size: 14)).foregroundStyle(Color.inkMuted).padding(.top, 30)
                    }
                    // Todos es todos, sin importar dónde esté la persona (Keyla, 12 Dic 2026).
                    // Con búsqueda, los negocios y lugares cuyo nombre coincide van primero.
                    let q = Self.fold(query)
                    let hits = q.isEmpty ? [] : list.filter { $0.place != nil && Self.fold($0.product.name).contains(q) }
                    let ids = Set(hits.map(\.id))
                    ForEach(hits + list.filter { !ids.contains($0.id) }) { row($0) }
                }
                .padding(.horizontal, Spacing.edge).padding(.vertical, 14)
            }
            Button {
                if let selected { onPick(selected); dismiss() }
            } label: {
                Text(selected.map { $0.productId.hasPrefix("spot:") } == true ? "Usar este lugar" : "Usar este producto").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(selected == nil ? Color.verde900.opacity(0.35) : Color.verde900, in: Capsule())
            }
            .buttonStyle(.plain).disabled(selected == nil)
            .padding(.horizontal, Spacing.edge).padding(.bottom, 12)
        }
        .background(Color.lienzo.ignoresSafeArea())
        .presentationDetents([.large])
        .task { await load() }
    }


    private func row(_ c: Choice) -> some View {
        let on = selected?.productId == c.product.productId
        return Button { selected = c.product } label: {
            HStack(spacing: 12) {
                CachedImage(urlString: c.product.imageUrl) { img in img.resizable().scaledToFill() } placeholder: { Color.arena }
                    .frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.product.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900).lineLimit(2)
                    if let b = c.product.businessName {
                        Text(b).font(.system(size: 13)).foregroundStyle(Color.inkMuted).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22)).foregroundStyle(on ? Color.verde900 : Color.pista)
            }
            .padding(12)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(on ? Color.verde900 : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// Minutos al negocio con la misma cuenta que el servidor (30 km/h + 5 min).
    private func minutes(_ spotId: String?) -> Int? {
        guard let id = spotId?.lowercased(),
              let s = SpotsStore.shared.spots.first(where: { $0.id.lowercased() == id }),
              let lat = s.lat, let lng = s.lng else { return nil }
        guard let me = LocationService.current?.userLocation else { return 15 }
        let km = me.distance(from: CLLocation(latitude: lat, longitude: lng)) / 1000
        return max(5, Int(((km * 2 + 5) / 5).rounded()) * 5)
    }

    private func minutes(lat: Double?, lng: Double?) -> Int? {
        guard let lat, let lng, let me = LocationService.current?.userLocation else { return nil }
        let km = me.distance(from: CLLocation(latitude: lat, longitude: lng)) / 1000
        return max(5, Int(((km * 2 + 5) / 5).rounded()) * 5)
    }

    private func load() async {
        if !saved.loaded { await saved.load() }
        async let a: [Choice] = loadAll()
        async let o: [Choice] = loadOrders()
        all = await a; orders = await o
        places = await loadPlaces()
        loading = false
    }

    /// Todos: los productos de los negocios de la zona (como «Productos locales» de Inicio).
    private func loadAll() async -> [Choice] {
        let spots = Array(SpotsStore.shared.spots.prefix(20))
        let pages = await withTaskGroup(of: [Choice].self) { group in
            for c in spots {
                group.addTask {
                    let items = (try? await APIClient.shared.fetchSpotProducts(spotId: c.id.lowercased()))?.items ?? []
                    return await MainActor.run {
                        items.map { p in Choice(product: SavedProduct(product: p, pres: nil, spotId: c.id, businessName: c.name),
                                                minutes: minutes(c.id)) }
                    }
                }
            }
            var out: [Choice] = []
            for await r in group { out += r }
            return out
        }
        return pages
    }

    /// Negocios y lugares turísticos de la zona: los del mapa y los de la guía del destino.
    private func loadPlaces() async -> [Choice] {
        var cards = SpotsStore.shared.spots
        let ids = cards.compactMap(\.destinationId)
        if let dest = Dictionary(grouping: ids, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key {
            let store = RouteStore.shared(forDestination: dest)
            _ = await store.ensureLoaded(destinationId: dest)
            var seen = Set(cards.map { $0.id.lowercased() })
            for p in store.route.places where seen.insert(p.id.uuidString.lowercased()).inserted {
                cards.append(APIPlaceCard(id: p.id.uuidString.lowercased(), name: p.name, destinationId: dest, destinationName: nil,
                                          lat: p.latitude, lng: p.longitude, distanceMeters: nil,
                                          coverUrl: p.coverUrl, coverUrls: p.coverUrl.map { [$0] }, coverPhotos: nil,
                                          coverAuthorName: nil, coverAuthorAvatarUrl: nil, category: p.categoryName,
                                          photoCount: p.coverUrl == nil ? 0 : 1, isNew: false, buddyCount: 0, buddies: []))
            }
        }
        return cards.map { c in
            let tourist = HomeRowsView.touristCategories.contains(HomeRowsView.categoryName(c))
            let p = SavedProduct(productId: "spot:" + c.id.lowercased(), spotId: c.id.lowercased(), name: c.name, price: nil,
                                 imageUrl: c.coverUrl, businessName: tourist ? "Lugar turístico" : (c.category ?? "Negocio"))
            return Choice(product: p, minutes: minutes(c.id) ?? minutes(lat: c.lat, lng: c.lng), place: c)
        }
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es"))
            .trimmingCharacters(in: .whitespaces)
    }

    /// Tus pedidos: los productos que pediste por chat a los negocios.
    private func loadOrders() async -> [Choice] {
        guard Session.isVerified, let convs = try? await APIClient.shared.businessConversations(farmId: nil) else { return [] }
        var seen = Set<String>(); var out: [Choice] = []
        for conv in convs.prefix(10) {
            guard let thread = try? await APIClient.shared.businessChatMessages(conversationId: conv.id) else { continue }
            for m in thread.messages.reversed() {
                guard let c = m.card, c.kind == "product", let pid = c.productId, seen.insert(pid).inserted else { continue }
                let spot = c.spotId ?? conv.spotId
                let p = SavedProduct(productId: pid, spotId: spot?.lowercased(), name: c.title, price: nil,
                                     imageUrl: c.imageUrl, businessName: conv.businessName)
                out.append(Choice(product: p, minutes: minutes(spot)))
            }
        }
        return out
    }
}

// MARK: - Yo · Tu estado

/// Sección «Tu estado» del perfil: crea uno o abre el que tienes activo.
struct TuEstadoCard: View {
    var avatarUrl: String? = nil
    @ObservedObject private var store = StatusStore.shared
    @State private var creating = false
    @State private var viewing: StatusGroup?

    @ObservedObject private var accounts = AccountStore.shared

    var body: some View {
        // Solo viajeros: como negocio no hay «Tu estado».
        if accounts.active == nil { card }
    }

    /// «Se ve por 18 horas más»: lo que le queda al estado más reciente.
    static func hoursLeft(_ g: StatusGroup) -> Int? {
        guard let last = g.statuses.compactMap({ StatusViewerView.date($0.createdAt) }).max() else { return nil }
        let left = last.addingTimeInterval(24 * 3600).timeIntervalSinceNow / 3600
        return max(1, Int(left.rounded(.up)))
    }

    private var card: some View {
        let mine = store.mine
        return HStack(spacing: 12) {
            Button {
                Haptic.light()
                if let mine { viewing = mine } else { creating = true }
            } label: {
                HStack(spacing: 12) {
                    if let s = mine?.statuses.last {
                        CachedImage(urlString: s.photoUrl) { img in img.resizable().scaledToFill() } placeholder: { Color.arena }
                            .frame(width: 41, height: 41).clipShape(Circle())
                            .padding(3).overlay(Circle().strokeBorder(Color.terracotta, lineWidth: 2.5))
                    } else {
                        Image(systemName: "plus").font(.system(size: 18, weight: .heavy)).foregroundStyle(Color.verde900)
                            .frame(width: 52, height: 52).background(Color.salvia100, in: Circle())
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tu estado").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                        if let mine, let h = Self.hoursLeft(mine) {
                            HStack(spacing: 4) {
                                Image(systemName: "clock").font(.system(size: 11, weight: .semibold))
                                Text(h == 1 ? "Se ve por 1 hora más" : "Se ve por \(h) horas más")
                            }
                            .font(.system(size: 12.5)).foregroundStyle(Color.inkMuted)
                        } else {
                            Text("Comparte tu día").font(.system(size: 12.5)).foregroundStyle(Color.inkMuted)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Un solo lugar para crear: «+ Nuevo» (tablero «Tu perfil rediseñado», 13 Dic 2026).
            Button { Haptic.light(); creating = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus").font(.system(size: 12, weight: .bold))
                    Text("Nuevo")
                }
                .font(.system(size: 13, weight: .bold)).foregroundStyle(Color.verde900)
                .padding(.horizontal, 12).frame(height: 36)
                .background(Color.lienzo, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Agregar un estado")
        }
        .padding(.leading, 10).padding(.trailing, 12).padding(.vertical, 10)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        .task { if !store.loaded { await store.load() } }
        .fullScreenCover(isPresented: $creating) { StatusCreateView() }
        .fullScreenCover(item: $viewing) { g in StatusViewerView(groups: [g], startGroup: 0) }
    }
}

/// Agregar un estado: cámara (una foto) y luego «Nuevo estado» con esa foto.
/// Lo usan el «+» de Yo y el de Comunidad, para que hagan lo mismo (Keyla, 13 Dic 2026).
struct AddStatusFlow: ViewModifier {
    @Binding var isPresented: Bool
    private struct Photo: Identifiable { let id = UUID(); let data: Data }
    @State private var photo: Photo?
    func body(content: Content) -> some View {
        content
            .photoCapture(isPresented: $isPresented, maxCount: 1) { datas in
                if let d = datas.first { photo = Photo(data: d) }
            }
            .fullScreenCover(item: $photo) { p in StatusCreateView(photo: p.data) }
    }
}

extension View {
    func addStatusFlow(isPresented: Binding<Bool>) -> some View { modifier(AddStatusFlow(isPresented: isPresented)) }
}


/// Pone el corazón a la derecha de «Responder a…».
private struct TrailingHeart<H: View, S: View>: ViewModifier {
    let heart: H
    let send: S
    func body(content: Content) -> some View {
        HStack(spacing: 2) { content; heart; send }
    }
}

/// «Actividad» de tu estado: quién lo vio, quién abrió el producto y quién dio
/// corazón (diseño «Visor · Actividad», Keyla 14 Dic 2026).
struct StatusViewersSheet: View {
    let statusId: String
    var productName: String = ""
    @Environment(\.dismiss) private var dismiss
    @State private var data: StatusViewersResponse?
    @State private var failed = false
    @State private var openPerson: StatusViewer?
    private let ink = Color(hex: "1E3A33")
    private let muted = Color(hex: "5F6B66")
    private let green = Color(hex: "2F6B60")

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                Capsule().fill(Color(hex: "DAD8CF")).frame(width: 40, height: 5)
                    .frame(maxWidth: .infinity).padding(.top, 10)
                HStack {
                    Text("Actividad").font(.system(size: 22, weight: .heavy)).tracking(-0.5).foregroundStyle(Color(hex: "1F4A42"))
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(ink)
                            .frame(width: 40, height: 40).background(Color(hex: "EEF0EE"), in: Circle())
                    }
                    .accessibilityLabel("Cerrar")
                }
                .padding(.top, 14)
                content
            }
            .padding(.horizontal, 20)
            .background(Color.white)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $openPerson) { v in
                TravelerProfileView(travelerId: v.id, previewName: v.name, previewAvatarUrl: v.avatarUrl)
                    .toolbar(.visible, for: .navigationBar)
            }
        }
        .task {
            do { data = try await APIClient.shared.fetchStatusViewers(statusId) } catch { failed = true }
        }
    }

    @ViewBuilder private var content: some View {
        if let data {
            HStack(spacing: 22) {
                stat(icon: "eye", color: muted, n: data.viewCount, label: data.viewCount == 1 ? "vista" : "vistas")
                if !productName.isEmpty {
                    stat(icon: "bag", color: green, n: data.openCount ?? data.viewers.filter { $0.openedAt != nil }.count,
                         label: "abrieron \(productName)")
                }
            }
            .padding(.top, 12).padding(.bottom, 16)
            .overlay(alignment: .bottom) { Rectangle().fill(Color(hex: "EEF0EE")).frame(height: 1) }
            if data.viewers.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "eye").font(.system(size: 26)).foregroundStyle(muted)
                    Text("Todavía nadie lo ha visto").font(.system(size: 15, weight: .semibold)).foregroundStyle(ink)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("LO VIERON").font(.system(size: 11, weight: .heavy)).tracking(1.6)
                    .foregroundStyle(Color(hex: "A8521F")).padding(.top, 16).padding(.bottom, 4)
                ScrollView {
                    LazyVStack(spacing: 0) { ForEach(data.viewers) { row($0) } }
                        .padding(.bottom, 30)
                }
                .scrollIndicators(.hidden)
            }
        } else if failed {
            Text("No se pudo cargar. Revisa tu conexión.").font(.system(size: 14)).foregroundStyle(muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func stat(icon: String, color: Color, n: Int, label: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 16, weight: .medium)).foregroundStyle(color)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(n)").font(.system(size: 18, weight: .heavy)).foregroundStyle(ink)
                Text(label).font(.system(size: 13)).foregroundStyle(muted).lineLimit(1)
            }
        }
    }

    private func row(_ v: StatusViewer) -> some View {
        Button { openPerson = v } label: {
            HStack(spacing: 12) {
                StatusAvatar(url: v.avatarUrl, name: v.name, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(v.name).font(.system(size: 15, weight: .bold)).foregroundStyle(ink).lineLimit(1)
                    if let o = v.openedAt, !productName.isEmpty {
                        HStack(spacing: 5) {
                            Image(systemName: "bag").font(.system(size: 11, weight: .semibold))
                            Text("Abrió \(productName) · hace \(StatusViewerView.shortAgo(StatusViewerView.date(o)))").lineLimit(1)
                        }
                        .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(green)
                    } else {
                        Text("hace \(StatusViewerView.shortAgo(StatusViewerView.date(v.viewedAt ?? "")))")
                            .font(.system(size: 12.5)).foregroundStyle(muted)
                    }
                }
                Spacer(minLength: 0)
                if v.liked {
                    Image(systemName: "heart.fill").font(.system(size: 19)).foregroundStyle(Color(hex: "E07A45"))
                        .accessibilityLabel("Le gustó")
                }
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
