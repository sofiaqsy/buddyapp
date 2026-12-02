import SwiftUI
import PhotosUI

// El dueño abre su lugar desde Mi negocio > Ubicaciones y ve el MISMO mapa y el
// MISMO panel que el visitante, con lo editable a mano (Keyla, 21 Nov 2026):
// "Añadir foto" en Fotos, la descripción en Información y "Añadir producto" en
// Productos. Nada de pantallas nuevas: el panel lee este contexto del entorno.

struct BusinessEditContext: Equatable {
    let businessId: String
    let locationId: String
    let spotId: String
}

private struct BusinessEditKey: EnvironmentKey {
    static let defaultValue: BusinessEditContext? = nil
}

extension EnvironmentValues {
    var businessEdit: BusinessEditContext? {
        get { self[BusinessEditKey.self] }
        set { self[BusinessEditKey.self] = newValue }
    }
}

/// Ruta desde Ubicaciones: abre el lugar como en Inicio, en modo edición.
struct BusinessPlaceRoute: Hashable {
    let businessId: String
    let locationId: String
    let spotId: String
    let destinationId: String?
    let name: String
    let lat: Double
    let lng: Double
    var noPlace: Bool = false
}

/// El lugar del dueño como lo abre Inicio, en modo edición. Si el destino aún no
/// llegó (se tocó la tarjeta muy rápido), lo busca antes de abrir el mapa: sin
/// destino el mapa no trae su panel.
struct BusinessPlaceScreen: View {
    let route: BusinessPlaceRoute
    @State private var destinationId: String?
    @State private var resolved = false

    var body: some View {
        if route.noPlace {
            // Sin local: el mismo panel sin mapa, en modo edición.
            NoPlacePanelScreen(spotId: route.spotId, name: route.name, lat: route.lat, lng: route.lng)
                .environment(\.businessEdit, BusinessEditContext(businessId: route.businessId,
                                                                 locationId: route.locationId, spotId: route.spotId))
        } else {
            mapScreen
        }
    }

    private var mapScreen: some View {
        Group {
            if resolved {
                PlaceGuideMapSheet(destinationId: destinationId, focusPlaceId: route.spotId,
                                   name: route.name, lat: route.lat, lng: route.lng)
                    .environment(\.businessEdit, BusinessEditContext(businessId: route.businessId,
                                                                     locationId: route.locationId, spotId: route.spotId))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            guard !resolved else { return }
            destinationId = route.destinationId
            if destinationId == nil,
               let found = try? await APIClient.shared.searchCuratedSpots(query: route.name) {
                destinationId = found.first { $0.id.lowercased() == route.spotId.lowercased() }?.destinationId
                dlog("🏪 [BusinessPlace] buscar destino \(route.spotId.prefix(8)) → \(found.map { "\($0.id.prefix(8)):\($0.destinationId ?? "nil")" }) → \(destinationId ?? "nil")")
            }
            resolved = true
        }
    }
}

/// Negocio sin local físico (Keyla, 22 Nov 2026): el MISMO panel del lugar, ya
/// abierto a pantalla completa, sin mapa detrás. Botón verde "Pedir por chat".
/// Volver: el chevron redondo o deslizar a la derecha. En Mi negocio, el mismo
/// panel en modo edición (lo da el entorno businessEdit).
struct NoPlacePanelScreen: View {
    let spotId: String
    let name: String
    var category: String? = nil
    var cover: String? = nil
    var lat: Double = 0
    var lng: Double = 0
    @Environment(\.dismiss) private var dismiss

    private var place: Place {
        var p = APIPlaceGuideSpot(id: spotId, name: name, lat: lat, lng: lng, coverUrl: cover).asPlace
        p.categoryName = category
        return p
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                CircleBackButton { dismiss() }
                Spacer()
            }
            .padding(.horizontal, Spacing.edge)
            .padding(.top, 8)
            PlaceGuideDetailSheet(
                place: place, destinationId: nil, buddyPresenceText: nil,
                isFavorite: false, onToggleFavorite: {},
                onNavigate: {}, onClose: { dismiss() },
                expanded: true,
                actionTitle: "Pedir por chat", actionIcon: "bubble.left.and.text.bubble.right",
                actionOpensChat: true,
                showsClose: false
            )
            Spacer(minLength: 0)
        }
        .background(Color.surface.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        // Deslizar a la derecha vuelve, como el panel del mapa (regla 28).
        .gesture(
            DragGesture(minimumDistance: 25)
                .onEnded { v in
                    let w = v.translation.width, h = v.translation.height
                    if w > 90, w > abs(h) * 2 { Haptic.light(); dismiss() }
                }
        )
    }
}

/// La tarjeta punteada de "Añadir foto" del panel del lugar, para cualquier "añadir".
struct DashedAddTile: View {
    let title: String
    var loading = false
    var side: CGFloat = 115
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Color.surface)
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            if loading {
                ProgressView().tint(Color.inkMuted)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "plus").font(.system(size: 20, weight: .light)).foregroundStyle(Color.brand)
                    Text(title).font(.system(size: 11)).foregroundStyle(Color.inkMuted)
                }
            }
        }
        .frame(width: side, height: side)
        .contentShape(Rectangle())
    }
}

/// Fotos del dueño por lugar, compartidas entre la tarjeta "Añadir foto", la fila
/// y la portada en Mi negocio. Viven en el servidor: el feed las usa de portada
/// con prioridad (Keyla, 22 Nov 2026).
/// Inicio guarda su lista de lugares; tras un cambio del dueño (foto, portada,
/// cobertura) se vuelve a pedir para que la portada nueva se vea al volver.
@MainActor
func refreshInicioAfterOwnerChange(_ reason: String) {
    let loc = LocationService.current?.userLocation
    Task {
        await SpotsStore.shared.refresh(lat: loc?.coordinate.latitude, lng: loc?.coordinate.longitude,
                                        reason: reason)
    }
}

@MainActor
final class OwnerPhotoStore: ObservableObject {
    static let shared = OwnerPhotoStore()
    @Published private(set) var bySpot: [String: [OwnerPhoto]] = [:]
    @Published var uploading: Set<String> = []
    @Published var errorText: String?

    func photos(_ spotId: String) -> [OwnerPhoto] { bySpot[spotId] ?? [] }
    func cover(_ spotId: String) -> String? { photos(spotId).first?.url }

    func load(_ spotId: String) async {
        guard let list = try? await APIClient.shared.fetchOwnerPhotos(spotId: spotId) else { return }
        // Una lectura que salió antes de terminar una subida llega vacía: no borra la foto recién subida
        // (Keyla, 26 Nov 2026: la tarjeta de una ubicación nueva quedaba gris).
        if list.isEmpty, !(bySpot[spotId] ?? []).isEmpty { return }
        bySpot[spotId] = list
    }

    func add(_ ctx: BusinessEditContext, images: [Data]) async {
        uploading.insert(ctx.spotId)
        defer { uploading.remove(ctx.spotId) }
        errorText = nil
        for data in images {
            do {
                let p = try await APIClient.shared.uploadOwnerPhoto(spotId: ctx.spotId, farmId: ctx.businessId, imageData: data)
                bySpot[ctx.spotId, default: []].append(p)
                refreshInicioAfterOwnerChange("foto del dueño")
            } catch {
                errorText = "No pudimos subir una foto. Intenta de nuevo."
                dlog("🏪 [OwnerPhotos] subir falló: \(error)")
            }
        }
        Haptic.success()
    }

    func makeCover(_ ctx: BusinessEditContext, _ photo: OwnerPhoto) async {
        do {
            try await APIClient.shared.setOwnerCover(spotId: ctx.spotId, farmId: ctx.businessId, photoId: photo.id)
            var list = photos(ctx.spotId).filter { $0.id != photo.id }
            list.insert(photo, at: 0)
            bySpot[ctx.spotId] = list
            refreshInicioAfterOwnerChange("portada del dueño")
            Haptic.success()
        } catch { errorText = "No pudimos cambiar la portada." }
    }

    func remove(_ ctx: BusinessEditContext, _ photo: OwnerPhoto) async {
        do {
            try await APIClient.shared.deleteOwnerPhoto(spotId: ctx.spotId, farmId: ctx.businessId, photoId: photo.id)
            bySpot[ctx.spotId] = photos(ctx.spotId).filter { $0.id != photo.id }
            refreshInicioAfterOwnerChange("foto del dueño quitada")
        } catch { errorText = "No pudimos quitar la foto." }
    }
}

/// "Añadir foto" del dueño: la misma tarjeta punteada, abre el selector de fotos
/// y sube cada foto al lugar (JPEG de hasta 1600 px, igual que Mi negocio).
struct BusinessAddPhotoTile: View {
    let ctx: BusinessEditContext
    @ObservedObject private var store = OwnerPhotoStore.shared
    @State private var showCapture = false
    private let maxPhotos = 10

    var body: some View {
        let count = store.photos(ctx.spotId).count
        // Cámara al instante, con la galería en la misma pantalla (Keyla, 26 Nov 2026).
        Button { showCapture = true } label: {
            DashedAddTile(title: "Añadir foto", loading: store.uploading.contains(ctx.spotId))
        }
        .buttonStyle(.plain)
        .disabled(store.uploading.contains(ctx.spotId) || count >= maxPhotos)
        .photoCapture(isPresented: $showCapture, maxCount: max(1, maxPhotos - count)) { datas in
            Task { await store.add(ctx, images: datas) }
        }
        .task { await store.load(ctx.spotId) }
    }
}

/// Las fotos del dueño en esta fila, del mismo tamaño que las demás. Mantener
/// presionada una: "Usar como portada" o "Quitar foto".
struct BusinessLocalPhotos: View {
    let ctx: BusinessEditContext
    var side: CGFloat = 115
    /// Alto de la foto; nil = cuadrada (Keyla, 23 Nov 2026: fotos más altas en el panel).
    var height: CGFloat? = nil
    /// Tocar una foto abre el visor de siempre (el mismo de las demás fotos).
    var onOpen: (String) -> Void = { _ in }
    var zoom: Namespace.ID? = nil
    @ObservedObject private var store = OwnerPhotoStore.shared
    @State private var pendingRemoval: OwnerPhoto?

    var body: some View {
        ForEach(Array(store.photos(ctx.spotId).enumerated()), id: \.element.id) { i, photo in
            CachedImage(urlString: photo.url) { img in img.resizable().scaledToFill() }
                .frame(width: side, height: height ?? side)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .modifier(OptionalZoomSource(id: photo.url, namespace: zoom))
                .contentShape(Rectangle())
                .onTapGesture { onOpen(photo.url) }
                .contextMenu {
                    if i != 0 {
                        Button { Task { await store.makeCover(ctx, photo) } } label: { Label("Usar como portada", systemImage: "star") }
                    }
                    Button(role: .destructive) { pendingRemoval = photo } label: { Label("Quitar foto", systemImage: "trash") }
                }
        }
        .confirmationDialog("¿Quitar esta foto?", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
                            titleVisibility: .visible) {
            Button("Quitar foto", role: .destructive) {
                if let p = pendingRemoval { Task { await store.remove(ctx, p) } }
                pendingRemoval = nil
            }
        } message: { Text("Los visitantes ya no la verán.") }
    }
}

/// Lo mismo para el visitante: las fotos del dueño primero en la fila, sin menú.
struct OwnerPhotosRow: View {
    let spotId: String
    var side: CGFloat = 115
    /// Alto de la foto; nil = cuadrada (Keyla, 23 Nov 2026: fotos más altas en el panel).
    var height: CGFloat? = nil
    var onOpen: (String) -> Void = { _ in }
    var zoom: Namespace.ID? = nil
    @ObservedObject private var store = OwnerPhotoStore.shared

    var body: some View {
        ForEach(store.photos(spotId)) { photo in
            CachedImage(urlString: photo.url) { img in img.resizable().scaledToFill() }
                .frame(width: side, height: height ?? side)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .modifier(OptionalZoomSource(id: photo.url, namespace: zoom))
                .contentShape(Rectangle())
                .onTapGesture { onOpen(photo.url) }
                .accessibilityAddTraits(.isButton)
        }
        .task { await store.load(spotId) }
    }
}

/// La descripción del negocio, editable en la pestaña Información. Mismo cuadro
/// de texto que "Información general" en Mi negocio.
struct BusinessPanelAbout: View {
    let ctx: BusinessEditContext
    @ObservedObject private var store = AccountStore.shared
    @State private var text = ""
    @FocusState private var focused: Bool
    private let maxAbout = 300

    private var saved: String { store.businesses.first { $0.id == ctx.businessId }?.about ?? "" }
    private var changed: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines) != saved }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                // Crece con el texto: siempre se lee completo, sin cortarse (Keyla, 26 Nov 2026).
                TextField("Cuenta qué ofreces, qué te hace especial y qué puede vivir el visitante.",
                          text: $text, axis: .vertical)
                    .lineLimit(4...)
                    .font(BT.callout).foregroundStyle(Color.ink)
                    .focused($focused)
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .onChange(of: text) { _, t in if t.count > maxAbout { text = String(t.prefix(maxAbout)) } }
            }
            .background(Color.canvas, in: RoundedRectangle(cornerRadius: 14))
            // Al llegar al máximo: borde y contador en rojo (Keyla, 26 Nov 2026).
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.errorRed, lineWidth: text.count >= maxAbout ? 1.5 : 0))
            if text.count >= maxAbout {
                Text("Llegaste al máximo de \(maxAbout) caracteres.").font(BT.caption1).foregroundStyle(Color.errorRed)
            }
            HStack {
                Text("\(text.count) de \(maxAbout)").font(BT.caption1)
                    .foregroundStyle(text.count >= maxAbout ? Color.errorRed : Color.inkMuted)
                Spacer()
                if changed {
                    Button {
                        guard var b = store.businesses.first(where: { $0.id == ctx.businessId }) else { return }
                        b.about = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        store.update(b)
                        focused = false
                        Haptic.success()
                    } label: {
                        Text("Guardar").font(BT.footnoteBold).foregroundStyle(Color.inkInverse)
                            .padding(.horizontal, 18).frame(height: 36).background(Color.brand, in: Capsule())
                    }
                    .buttonStyle(.pressable)
                }
            }
        }
        .onAppear { text = saved }
    }
}

// MARK: - Cobertura de entrega (Keyla, 22 Nov 2026)
// Destinos (distritos) donde el negocio entrega. El visitante ve una fila
// "Cobertura" en Información; el dueño la edita ahí mismo, con la búsqueda de
// destinos que ya usa la app.

@MainActor
final class CoverageStore: ObservableObject {
    static let shared = CoverageStore()
    @Published private(set) var bySpot: [String: [CoverageDestination]] = [:]

    func list(_ spotId: String) -> [CoverageDestination] { bySpot[spotId] ?? [] }

    func load(_ spotId: String) async {
        if let l = try? await APIClient.shared.fetchCoverage(spotId: spotId) { bySpot[spotId] = l }
    }

    func save(_ ctx: BusinessEditContext, _ list: [CoverageDestination]) async -> Bool {
        do {
            bySpot[ctx.spotId] = try await APIClient.shared.setCoverage(spotId: ctx.spotId, farmId: ctx.businessId,
                                                                        destinationIds: list.map(\.id))
            refreshInicioAfterOwnerChange("cobertura")
            Haptic.success()
            return true
        } catch { return false }
    }
}

/// Fila de Información: "Cobertura · Entrega a domicilio en Breña, San Isidro".
/// Sin cobertura no se muestra nada.
struct CoverageRow: View {
    let spotId: String
    @ObservedObject private var store = CoverageStore.shared

    var body: some View {
        let names = store.list(spotId).compactMap(\.name)
        Group {
            if !names.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Cobertura").font(BT.footnoteBold).foregroundStyle(Color.ink)
                    Text("Entrega a domicilio en " + names.joined(separator: ", "))
                        .font(BT.footnote).foregroundStyle(Color.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task { await store.load(spotId) }
    }
}

/// Elegir destinos: chips con "x" y el buscador de destinos de la app. Lo usan
/// "Cobertura" (en Información) y "No tengo local físico" (Agregar ubicación).
struct DestinationChipsPicker: View {
    @Binding var selection: [CoverageDestination]
    var placeholder = "Agrega un lugar, ej. Breña"
    /// Sobre el fondo de la pantalla va en blanco; dentro del panel, en el tono del fondo.
    var fieldColor: Color = .canvas
    @State private var query = ""
    @State private var results: [APIDestination] = []
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !selection.isEmpty {
                FlowChips(items: selection) { d in selection.removeAll { $0.id == d.id } }
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.inkMuted)
                TextField(placeholder, text: $query)
                    .font(BT.callout)
                    .autocorrectionDisabled()
                    .onChange(of: query) { _, q in search(q) }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(fieldColor, in: Capsule())
            ForEach(results.filter { r in !selection.contains { $0.id == r.id } }.prefix(5)) { d in
                Button {
                    query = ""; results = []
                    selection.append(CoverageDestination(id: d.id, name: d.name))
                } label: {
                    HStack {
                        LocationPin(size: 13)
                        Text(d.name).font(BT.footnoteBold).foregroundStyle(Color.ink)
                        Spacer()
                        Image(systemName: "plus").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.brand)
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func search(_ q: String) {
        searchTask?.cancel()
        let t = q.trimmingCharacters(in: .whitespaces)
        guard t.count >= 2 else { results = []; return }
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let r = (try? await APIClient.shared.searchDestinations(query: t, limit: 8))?.items ?? []
            // Sin repetir: la búsqueda puede traer el mismo destino dos veces.
            var seen = Set<String>()
            if !Task.isCancelled { results = r.filter { $0.source != "place" && seen.insert($0.id).inserted } }
        }
    }
}

/// "Cobertura" en Información: el mismo selector, y cada cambio se guarda.
struct CoverageEditor: View {
    let ctx: BusinessEditContext
    @ObservedObject private var store = CoverageStore.shared
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cobertura").font(BT.footnoteBold).foregroundStyle(Color.ink)
            DestinationChipsPicker(selection: Binding(
                get: { store.list(ctx.spotId) },
                set: { new in
                    Task {
                        let ok = await store.save(ctx, new)
                        errorText = ok ? nil : "No pudimos guardar. Intenta de nuevo."
                    }
                }))
            if let errorText { Text(errorText).font(BT.caption1).foregroundStyle(Color.errorRed) }
        }
        .task { await store.load(ctx.spotId) }
    }
}

/// Chips de destinos con una "x" para quitar, en filas que se acomodan solas.
private struct FlowChips: View {
    let items: [CoverageDestination]
    let onRemove: (CoverageDestination) -> Void
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items) { d in
                    HStack(spacing: 6) {
                        Text(d.name ?? "").font(BT.footnote).foregroundStyle(Color.brand)
                        Button { onRemove(d) } label: {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.brand)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Quitar \(d.name ?? "")")
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.sageTint, in: Capsule())
                }
            }
        }
    }
}

// MARK: - Nuevo producto en pasos

/// Nuevo producto en 2 pasos (Keyla, 26 Nov 2026): 1 Foto (4:5, como en
/// Inicio), 2 Nombre y precio. Mismo estilo que "Agrega tu negocio": una pregunta por
/// pantalla, contador arriba, botón grande abajo. Al crear: producto en la
/// tienda, su presentación y la foto en esa presentación.
struct NewProductFlow: View {
    let farmId: String
    /// Producto ya creado: el flujo agrega solo una presentación (sin nombre).
    var existing: FincasProduct? = nil
    /// Elegido «Producto» en «¿Qué vas a ofrecer?»: no cambia a unidades de servicio (2 Dic 2026).
    var forceProduct = false
    /// Al publicar: vuelve a la lista (cierra también la pantalla de elegir).
    var onDone: (() -> Void)? = nil

    enum Step: Int { case photo = 1, details }
    @Environment(\.dismiss) private var dismiss
    @State private var step: Step = .photo
    @State private var showCapture = false
    @State private var photo: UIImage?
    @State private var name = ""
    @State private var desc = ""
    @State private var size = "250"
    @State private var unit = "g"
    @State private var price = ""
    @State private var showExamples = false
    @State private var busy = false
    @State private var errorText: String?
    @State private var isService = false
    // Llaves fijas: reintentar "Crear" no duplica nada.
    @State private var productKey = UUID().uuidString
    @State private var presKey = UUID().uuidString
    @State private var photoKey = UUID().uuidString
    @State private var createdProductId: String?
    @State private var createdPresId: String?
    @FocusState private var focus: Field?
    enum Field { case name, size, price }

    @State private var galleryItem: PhotosPickerItem?

    // Rediseño con los tableros «Nuevo producto · 1. Foto» y «2. Nombre y precio» (2 Dic 2026):
    // arriba cerrar + barra de pasos; abajo una barra blanca fija con el botón.
    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: step == .photo ? 18 : 20) {
                    switch step {
                    case .photo: photoStep
                    case .details: detailsStep
                    }
                    if let errorText { Text(errorText).font(BT.footnote).foregroundStyle(Color.errorRed) }
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ProductBottomBar(hint: bottomHint,
                             title: step == .photo ? "Siguiente" : (existing == nil ? (isService ? "Publicar servicio" : "Publicar producto") : "Agregar presentación"),
                             enabled: canGoOn, busy: busy) {
                focus = nil
                switch step {
                case .photo: step = .details
                case .details: Task { await create() }
                }
            }
        }
        .background(Color.lienzo)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { AppRouter.shared.hideTabBar += 1 }
        .onDisappear { AppRouter.shared.hideTabBar = max(0, AppRouter.shared.hideTabBar - 1) }
        .task {
            isService = forceProduct ? false : await OfferUnits.businessIsService(farmId)
            // Un servicio empieza en "por persona" (si aún no se tocó la medida).
            if isService, unit == "g", size == "250" { unit = "por persona"; size = "1" }
        }
        .animation(.easeInOut(duration: 0.2), value: step)
        .photoCapture(isPresented: $showCapture) { datas in
            if let d = datas.first, let img = UIImage(data: d) { photo = img }
        }
        .onChange(of: galleryItem) { _, item in
            guard let item else { return }
            Task {
                if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d) { photo = img }
                galleryItem = nil
            }
        }
    }

    private var bottomHint: String? {
        switch step {
        case .photo: return photo == nil ? "Agrega al menos una foto para continuar" : nil
        case .details: return existing == nil ? "La descripción la puedes agregar después." : nil
        }
    }

    // MARK: Encabezado: cerrar, barra de 2 pasos y «1/2»

    private var header: some View {
        HStack(spacing: 12) {
            CircleBackButton { goBack() }
            HStack(spacing: 6) {
                ForEach(1...2, id: \.self) { i in
                    Capsule().fill(i <= step.rawValue ? Color.verde900 : Color(hex: "D8D6CD")).frame(height: 6)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Paso \(step.rawValue) de 2")
            Text("\(step.rawValue)/2").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.inkMuted)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private var noun: String { existing != nil ? "presentación" : (isService ? "servicio" : "producto") }

    // MARK: Paso 1: la foto

    @ViewBuilder
    private var photoStep: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProductEyebrow(text: "Nuevo \(noun) · Foto")
            Text(existing == nil ? "¿Qué vas a vender?" : "Foto de la presentación")
                .font(.system(size: 28, weight: .heavy)).tracking(-0.7).foregroundStyle(Color.verde900)
                .accessibilityAddTraits(.isHeader)
            Text("Empieza con una foto. Es lo primero que ven los viajeros.")
                .font(.system(size: 14)).foregroundStyle(Color.inkMuted)
        }
        ZStack {
            if let photo {
                Image(uiImage: photo).resizable().scaledToFill()
                    .frame(maxWidth: .infinity).frame(height: 300).clipped()
            } else {
                Color(hex: "E9EDE6")
            }
            VStack(spacing: 16) {
                if photo == nil {
                    BuddyIcon(name: .fotos, size: 28)
                        .frame(width: 64, height: 64).background(Color.white, in: Circle())
                    // Una sola foto: el servidor guarda una por producto (Keyla, 2 Dic 2026).
                    Text("Agrega una foto").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                }
                Spacer(minLength: 0).frame(maxHeight: photo == nil ? 0 : .infinity)
                HStack(spacing: 10) {
                    Button { showCapture = true } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "camera").font(.system(size: 16, weight: .semibold))
                            Text(photo == nil ? "Tomar foto" : "Otra foto").font(.system(size: 14, weight: .bold))
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 18).frame(height: 46)
                        .background(Color.verde900, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    PhotosPicker(selection: $galleryItem, matching: .images) {
                        HStack(spacing: 8) {
                            BuddyIcon(name: .fotos, size: 18)
                            Text("Galería").font(.system(size: 14, weight: .bold)).foregroundStyle(Color.verde900)
                        }
                        .padding(.horizontal, 18).frame(height: 46)
                        .background(Color.white, in: Capsule())
                    }
                }
            }
            .padding(20)
        }
        .frame(height: 300)
        .clipShape(RoundedRectangle(cornerRadius: 28))
        .overlay {
            if photo == nil {
                RoundedRectangle(cornerRadius: 28).strokeBorder(Color(hex: "B9B7AE"), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            Text("Para una buena foto").font(.system(size: 13, weight: .heavy)).foregroundStyle(Color.verde900)
            ForEach(["Con luz natural, cerca de una ventana", "El producto completo y con su etiqueta",
                     "Fondo simple: una mesa, madera o tela"], id: \.self) { t in
                HStack(spacing: 8) {
                    BuddyIcon(name: .listo, size: 16, color: .success)
                    Text(t).font(.system(size: 13)).foregroundStyle(Color.verde900)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
    }

    // MARK: Paso 2: nombre y primera presentación

    @ViewBuilder
    private var detailsStep: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProductEyebrow(text: "Nuevo \(noun) · Datos")
            Text(title).font(.system(size: 28, weight: .heavy)).tracking(-0.7).foregroundStyle(Color.verde900)
                .accessibilityAddTraits(.isHeader)
        }
        // La foto elegida; tocarla vuelve al paso 1 para cambiarla.
        HStack(spacing: 12) {
            if let photo {
                Image(uiImage: photo).resizable().scaledToFill()
                    .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 14))
                    .accessibilityLabel("Foto elegida")
            }
            Button { focus = nil; step = .photo } label: {
                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.verde900)
                    .frame(width: 56, height: 56)
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color(hex: "B9B7AE"), style: StrokeStyle(lineWidth: 2, dash: [5, 4])))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cambiar foto")
        }
        if existing == nil {
            VStack(alignment: .leading, spacing: 8) {
                Text("Nombre").font(.system(size: 14, weight: .heavy)).foregroundStyle(Color.verde900)
                TextField(isService ? "Ej. Paseo en bote" : "Ej. Café tostado blend", text: $name)
                    .focused($focus, equals: .name)
                    .font(.system(size: 15)).foregroundStyle(Color.verde900)
                    .productField(focused: focus == .name)
            }
        }
        // Sin «Categoría» ni «Tipo»: el servidor aún no los guarda (Keyla, 2 Dic 2026).
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(existing == nil ? "Primera presentación" : "Presentación").font(.system(size: 14, weight: .heavy)).foregroundStyle(Color.verde900)
                Text(isService ? "Cómo cobras y cuánto cuesta. Luego puedes agregar otras opciones."
                               : "El tamaño y precio que más vendes. Luego puedes agregar otros (ej. 500 g, 1 kg).")
                    .font(.system(size: 12)).foregroundStyle(Color.inkMuted)
            }
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(OfferUnits.isService(unit) ? "Cobro" : "Cantidad").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.inkMuted)
                    HStack(spacing: 0) {
                        if !OfferUnits.isService(unit) {
                            TextField("250", text: $size).keyboardType(.decimalPad)
                                .focused($focus, equals: .size)
                                .font(.system(size: 16, weight: .bold)).foregroundStyle(Color.verde900)
                                .padding(.horizontal, 14)
                        }
                        Menu {
                            OfferUnitMenuItems(isService: isService) { u in
                                unit = u
                                if OfferUnits.isService(u) { size = "1" }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(unit).font(.system(size: 14, weight: .bold)).foregroundStyle(Color.verde900).lineLimit(1)
                                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.verde900)
                            }
                            .padding(.horizontal, 12).frame(maxHeight: .infinity)
                            .frame(maxWidth: OfferUnits.isService(unit) ? .infinity : nil)
                            .background(Color.lienzo)
                        }
                        .accessibilityLabel("Unidad: \(unit)")
                    }
                    .frame(height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(focus == .size ? Color.verde900 : Color(hex: "DAD8CF"), lineWidth: focus == .size ? 2 : 1))
                }
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Precio").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.inkMuted)
                    HStack(spacing: 6) {
                        Text("S/").font(.system(size: 15, weight: .heavy)).foregroundStyle(Color.inkMuted)
                        TextField("12.00", text: $price).keyboardType(.decimalPad)
                            .focused($focus, equals: .price)
                            .font(.system(size: 16, weight: .heavy)).foregroundStyle(Color.verde900)
                    }
                    .padding(.horizontal, 14).frame(height: 50)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(focus == .price ? Color.verde900 : Color(hex: "DAD8CF"), lineWidth: focus == .price ? 2 : 1))
                    .onTapGesture { focus = .price }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(16)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        previewCard
    }

    private var title: String {
        switch step {
        case .photo: return existing == nil ? "¿Qué vas a vender?" : "Foto de la presentación"
        case .details: return existing == nil ? "Nombre y precio" : "Tamaño y precio"
        }
    }

    // Antes de publicar se ve como lo verá el viajero en la ficha (tablero «2. Nombre y precio»).
    private var previewCard: some View {
        let shownName = existing?.name ?? (name.trimmingCharacters(in: .whitespaces).isEmpty
            ? (isService ? "Nombre del servicio" : "Nombre del producto") : name.trimmingCharacters(in: .whitespaces))
        let label = OfferUnits.isService(unit) ? unit : (size.isEmpty ? "" : "\(size) \(unit)")
        return VStack(alignment: .leading, spacing: 10) {
            ProductEyebrow(text: "Así lo verán en tu ficha")
            HStack(spacing: 12) {
                Group {
                    if let photo { Image(uiImage: photo).resizable().scaledToFill() } else { Color.paleSage }
                }
                .frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 3) {
                    Text(shownName).font(.system(size: 16, weight: .heavy)).foregroundStyle(Color.verde900).lineLimit(2)
                    if !label.isEmpty { Text(label).font(.system(size: 13)).foregroundStyle(Color.inkMuted) }
                    if let v = number(price) {
                        Text("S/ " + String(format: "%.2f", v)).font(.system(size: 15, weight: .heavy)).foregroundStyle(Color.verde900)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("Pedir").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.white)
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(Color.verde900, in: Capsule())
                    .accessibilityHidden(true)
            }
            .padding(12)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
            .shadow(color: .black.opacity(0.05), radius: 5, y: 2)
        }
    }

    // MARK: Botón de abajo

    private var canGoOn: Bool {
        switch step {
        case .photo: return photo != nil
        case .details: return (existing != nil || !name.trimmingCharacters(in: .whitespaces).isEmpty) && number(size).map { $0 > 0 } == true && number(price).map { $0 >= 0 } == true
        }
    }

    private var footer: some View {
        Button {
            focus = nil
            switch step {
            case .photo: step = .details
            case .details: Task { await create() }
            }
        } label: {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(Color.inkInverse) }
                Text(step == .details ? (existing == nil ? "Crear producto" : "Crear presentación") : "Siguiente").font(BT.footnoteBold)
            }
            .frame(maxWidth: .infinity).frame(height: 52)
            .background(canGoOn ? Color.brand : Color.inkMuted.opacity(0.2), in: Capsule())
            .foregroundStyle(canGoOn ? Color.inkInverse : Color.inkMuted)
        }
        .buttonStyle(.plain)
        .disabled(!canGoOn || busy)
    }

    private func goBack() {
        focus = nil
        switch step {
        case .photo: dismiss()
        case .details: step = .photo
        }
    }

    private func number(_ t: String) -> Double? {
        Double(t.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
    }

    // MARK: Crear: producto en la tienda, presentación y foto

    private func create() async {
        guard let s = number(size), let p = number(price), let img = photo else { return }
        errorText = nil
        busy = true
        defer { busy = false }
        do {
            let productId: String
            if let id = existing?.id ?? createdProductId { productId = id } else {
                productId = try await FincasAuth.createProduct(farmId: farmId, name: name.trimmingCharacters(in: .whitespaces),
                                                               description: desc, key: productKey)
                createdProductId = productId
                try await FincasAuth.updateProduct(farmId: farmId, productId: productId, fields: ["status": "active"])
            }
            let presId: String
            if let id = createdPresId { presId = id } else {
                guard let id = try await FincasAuth.createPresentation(
                    farmId: farmId, productId: productId,
                    fields: ["packSize": s, "unit": unit, "price": (p * 100).rounded() / 100, "visible": true],
                    key: presKey) else {
                    errorText = "No recibimos la presentación. Revisa tu lista de productos."
                    return
                }
                presId = id
                createdPresId = id
            }
            guard let jpg = img.limitedToMaxDimension(1600).jpegData(compressionQuality: 0.8) else { return }
            _ = try await FincasAuth.uploadPresentationPhoto(farmId: farmId, productId: productId, presentationId: presId,
                                                              jpeg: jpg, key: photoKey)
            Haptic.success()
            NotificationCenter.default.post(name: .fincasProductsChanged, object: farmId)
            refreshInicioAfterOwnerChange("producto nuevo")
            if let onDone { onDone() } else { dismiss() }
        } catch {
            errorText = error.localizedDescription
        }
    }
}


/// "?" junto a "Nueva presentación": qué es y un ejemplo (Keyla, 26 Nov 2026).
struct PresentationHelpButton: View {
    var isService = false
    @State private var open = false
    var body: some View {
        Button { open = true } label: {
            Image(systemName: "questionmark.circle").font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.brand)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("¿Qué es una presentación?")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("¿Qué es una presentación?").font(BT.footnoteBold).foregroundStyle(Color.ink)
                Text(isService ? "Es otra forma de ofrecer el mismo servicio: otro tipo o duración, con su precio y su foto."
                               : "Es otra forma de vender el mismo producto: otro tamaño o empaque, con su precio y su foto.")
                    .font(BT.footnote).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
                Text(isService ? "Ej. Habitación simple a S/ 120 por noche y doble a S/ 170 por noche."
                               : "Ej. Café en bolsa de 250 g a S/ 20 y en bolsa de 1 kg a S/ 60.")
                    .font(BT.footnote).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(width: 280)
            .presentationCompactAdaptation(.popover)
        }
    }
}

/// Productos y servicios (Keyla, 29 Nov 2026): un negocio de servicios (transporte,
/// guías, hospedaje, recreo) cobra "por noche", "por persona"… en vez de g o kg.
/// La unidad se guarda tal cual ("por noche"); con cantidad 1 la etiqueta es solo la unidad.
enum OfferUnits {
    static let product = ["g", "kg", "ml", "L", "unidad"]
    static let service = ["por persona", "por grupo", "por noche", "por día", "por hora", "por recorrido", "por viaje"]
    static func isService(_ unit: String) -> Bool { unit.hasPrefix("por ") }

    @MainActor private static var cache: [String: Bool] = [:]

    /// Si la categoría principal del negocio es de servicios.
    @MainActor static func businessIsService(_ farmId: String) async -> Bool {
        if let v = cache[farmId] { return v }
        async let c = try? await APIClient.shared.fetchSpotCategories()
        async let f = try? await APIClient.shared.fetchFarmCategories(farmId: farmId)
        let (cats, farm) = await (c, f)
        guard let main = farm?.main, let name = cats?.first(where: { $0.id == main })?.name else { return false }
        let v = HomeRowsView.isServiceCategory(name)
        cache[farmId] = v
        return v
    }
}

/// El menú de unidades con los dos grupos; primero el del tipo de negocio.
struct OfferUnitMenuItems: View {
    let isService: Bool
    let pick: (String) -> Void
    var body: some View {
        let groups = isService ? [("Servicios", OfferUnits.service), ("Productos", OfferUnits.product)]
                               : [("Productos", OfferUnits.product), ("Servicios", OfferUnits.service)]
        ForEach(groups, id: \.0) { g in
            Section(g.0) { ForEach(g.1, id: \.self) { u in Button(u) { pick(u) } } }
        }
    }
}

// MARK: - Piezas de las pantallas de productos (tableros «Productos», 2 Dic 2026)

/// Fila de una presentación: foto, etiqueta, «Agotado», precio y chevron
/// (tablero «Productos · 1. Lista de productos», 2 Dic 2026).
struct ProductPresentationRow: View {
    let photoUrl: String?
    let label: String
    let price: Double?
    var soldOut = false
    var hidden = false
    var body: some View {
        HStack(spacing: 12) {
            CachedImage(urlString: photoUrl) { img in img.resizable().scaledToFill() } placeholder: {
                BuddyIcon(name: .productos, size: 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paleSage)
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .opacity(soldOut || hidden ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                if hidden { Text("Oculta").font(.system(size: 13)).foregroundStyle(Color.inkMuted) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if soldOut { SoldOutChip() }
            if let price {
                Text("S/ " + String(format: "%.2f", price)).font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(Color.verde900).opacity(soldOut || hidden ? 0.5 : 1)
                    .lineLimit(1).fixedSize()
            }
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

struct SoldOutChip: View {
    var body: some View {
        Text("Agotado").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.terracota600)
            .padding(.horizontal, 8).frame(height: 22)
            .background(Color.terracota50, in: Capsule())
    }
}

/// Texto pequeño en mayúsculas, color terracota (encabezados de los tableros).
struct ProductEyebrow: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 11, weight: .bold)).tracking(1.2).foregroundStyle(Color.terracota600)
    }
}

/// Barra blanca fija abajo con el botón principal (Siguiente, Publicar producto, Guardar cambios).
struct ProductBottomBar: View {
    var hint: String? = nil
    let title: String
    var enabled = true
    var busy = false
    let action: () -> Void
    var body: some View {
        VStack(spacing: 8) {
            if let hint {
                Text(hint).font(.system(size: 12)).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
            }
            Button(action: action) {
                HStack(spacing: 8) {
                    if busy { ProgressView().tint(.white) }
                    Text(title).font(.system(size: 16, weight: .bold))
                }
                .frame(maxWidth: .infinity).frame(height: 52)
                .background(enabled ? Color.verde900 : Color(hex: "E2E0D8"), in: Capsule())
                .foregroundStyle(enabled ? Color.white : Color(hex: "8A8F8B"))
            }
            .buttonStyle(.plain)
            .disabled(!enabled || busy)
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24)
                .fill(Color.white)
                .shadow(color: .black.opacity(0.06), radius: 8, y: -4)
                .ignoresSafeArea(edges: .bottom)
        )
    }
}

/// Campo blanco con borde suave, como en los tableros (alto 50, esquinas 16).
struct ProductFieldBox: ViewModifier {
    var focused = false
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 16).frame(height: 50)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(focused ? Color.verde900 : Color(hex: "DAD8CF"), lineWidth: focused ? 2 : 1))
    }
}
extension View {
    func productField(focused: Bool = false) -> some View { modifier(ProductFieldBox(focused: focused)) }
}

/// Chip para elegir una opción (unidad): verde lleno si está elegido.
struct ProductChoiceChip: View {
    let title: String
    let selected: Bool
    var height: CGFloat = 40
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: selected ? .bold : .semibold))
                .foregroundStyle(selected ? Color.white : Color.verde900)
                .padding(.horizontal, 16).frame(height: height)
                .background(selected ? Color.verde900 : Color.white, in: Capsule())
                .overlay { if !selected { Capsule().stroke(Color(hex: "DAD8CF"), lineWidth: 1) } }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - ¿Qué vas a ofrecer? (tablero «1. ¿Producto o servicio?», 2 Dic 2026)

/// Primera pantalla de «Agregar producto o servicio»: elige y pide solo los datos de ese tipo.
struct OfferKindChoiceView: View {
    let farmId: String
    enum Kind: String, Hashable { case product, service }
    @Environment(\.dismiss) private var dismiss
    @State private var kind: Kind? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack { CircleBackButton { dismiss() }; Spacer() }
                VStack(alignment: .leading, spacing: 4) {
                    ProductEyebrow(text: "Agregar a tu ficha")
                    Text("¿Qué vas a ofrecer?").font(.system(size: 28, weight: .heavy)).tracking(-0.7)
                        .foregroundStyle(Color.verde900).accessibilityAddTraits(.isHeader)
                    Text("Elige uno. Así te pedimos solo los datos que necesitas.")
                        .font(.system(size: 14)).foregroundStyle(Color.inkMuted)
                }
                .padding(.top, 4)
                card(.product, icon: .productos, title: "Producto", text: "Algo que el viajero compra y se lleva.",
                     examples: ["Café", "Miel", "Artesanía", "Ropa"])
                card(.service, icon: .eventos, title: "Servicio",
                     text: "Una experiencia con fecha y hora. El viajero te pide una reserva.",
                     examples: ["Tour", "Cata", "Taller", "Hospedaje", "Transporte"])
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle").font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.verde900)
                    Text("En los dos casos, el viajero te escribe por chat y el pago lo coordinan directamente contigo.")
                        .font(.system(size: 13)).foregroundStyle(Color.verde900)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 16))
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 120)
        }
        .background(Color.lienzo)
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(item: $kind) { k in
            switch k {
            case .product: NewProductFlow(farmId: farmId, forceProduct: true, onDone: { dismiss() })
            case .service: NewServiceView(farmId: farmId, onDone: { dismiss() })
            }
        }
    }

    private func card(_ k: Kind, icon: BuddyIconName, title: String, text: String, examples: [String]) -> some View {
        Button { kind = k } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    BuddyIcon(name: icon, size: 28)
                        .frame(width: 56, height: 56).background(Color.paleSage, in: RoundedRectangle(cornerRadius: 18))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.system(size: 18, weight: .heavy)).foregroundStyle(Color.verde900)
                        Text(text).font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.inkMuted)
                }
                FlowLayout(spacing: 6) {
                    ForEach(examples, id: \.self) { e in
                        Text(e).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.verde900)
                            .padding(.horizontal, 10).frame(height: 26)
                            .background(Color.lienzo, in: Capsule())
                    }
                }
            }
            .padding(20)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(.pressable)
    }
}

// MARK: - Nuevo servicio (tablero «Servicio · 2. Nuevo servicio», 2 Dic 2026)

/// Guarda solo lo que hoy cabe: un producto con una presentación de unidad «por persona» o
/// «por grupo» (precio), su foto y una descripción. Tipo, duración, grupo, horarios,
/// anticipación, qué incluye y punto de encuentro esperan el plan de reservas.
struct NewServiceView: View {
    let farmId: String
    var onDone: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var photo: UIImage?
    @State private var showCapture = false
    @State private var galleryItem: PhotosPickerItem?
    @State private var name = ""
    @State private var price = ""
    @State private var unit = "por persona"
    @State private var desc = ""
    @State private var busy = false
    @State private var errorText: String?
    // Llaves fijas: reintentar «Publicar servicio» no duplica nada.
    @State private var productKey = UUID().uuidString
    @State private var presKey = UUID().uuidString
    @State private var photoKey = UUID().uuidString
    @State private var createdProductId: String?
    @State private var createdPresId: String?
    @FocusState private var focus: Field?
    enum Field { case name, price, desc }

    private var priceValue: Double? { Double(price.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) }
    private var canPublish: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && (priceValue ?? -1) >= 0 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                CircleBackButton { dismiss() }
                VStack(alignment: .leading, spacing: 1) {
                    ProductEyebrow(text: "Nuevo servicio")
                    Text("Tour o experiencia").font(.system(size: 16, weight: .heavy)).foregroundStyle(Color.verde900)
                }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    photoSection
                    VStack(alignment: .leading, spacing: 8) {
                        label("Nombre")
                        TextField("Ej. Tour por la finca y cata de café", text: $name)
                            .focused($focus, equals: .name)
                            .font(.system(size: 15)).foregroundStyle(Color.verde900)
                            .productField(focused: focus == .name)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        label("Precio")
                        HStack(spacing: 10) {
                            HStack(spacing: 8) {
                                Text("S/").font(.system(size: 16, weight: .heavy)).foregroundStyle(Color.inkMuted)
                                TextField("35.00", text: $price).keyboardType(.decimalPad)
                                    .focused($focus, equals: .price)
                                    .font(.system(size: 17, weight: .heavy)).foregroundStyle(Color.verde900)
                                    .accessibilityLabel("Precio")
                            }
                            .productField(focused: focus == .price)
                            .onTapGesture { focus = .price }
                            HStack(spacing: 6) {
                                ProductChoiceChip(title: "Por persona", selected: unit == "por persona", height: 50) { unit = "por persona" }
                                ProductChoiceChip(title: "Por grupo", selected: unit == "por grupo", height: 50) { unit = "por grupo" }
                            }
                            .fixedSize()
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        (Text("Descripción").font(.system(size: 14, weight: .heavy))
                         + Text(" (opcional)").font(.system(size: 14, weight: .medium)).foregroundColor(Color.inkMuted))
                            .foregroundStyle(Color.verde900)
                        TextField("Qué van a vivir, qué incluye y dónde se encuentran.", text: $desc, axis: .vertical)
                            .focused($focus, equals: .desc)
                            .lineLimit(3...6)
                            .font(.system(size: 15)).foregroundStyle(Color.verde900)
                            .padding(.horizontal, 16).padding(.vertical, 14)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(focus == .desc ? Color.verde900 : Color(hex: "DAD8CF"), lineWidth: focus == .desc ? 2 : 1))
                            .onChange(of: desc) { _, v in if v.count > 300 { desc = String(v.prefix(300)) } }
                    }
                    preview
                    if let errorText { Text(errorText).font(BT.footnote).foregroundStyle(Color.errorRed) }
                }
                .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ProductBottomBar(title: "Publicar servicio", enabled: canPublish, busy: busy) {
                focus = nil
                Task { await publish() }
            }
        }
        .background(Color.lienzo)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { AppRouter.shared.hideTabBar += 1 }
        .onDisappear { AppRouter.shared.hideTabBar = max(0, AppRouter.shared.hideTabBar - 1) }
        .photoCapture(isPresented: $showCapture) { datas in
            if let d = datas.first, let img = UIImage(data: d) { photo = img }
        }
        .onChange(of: galleryItem) { _, item in
            guard let item else { return }
            Task {
                if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d) { photo = img }
                galleryItem = nil
            }
        }
    }

    private func label(_ t: String) -> some View {
        Text(t).font(.system(size: 14, weight: .heavy)).foregroundStyle(Color.verde900)
    }

    // Una sola foto: el servidor guarda una por servicio (2 Dic 2026).
    @ViewBuilder
    private var photoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            label("Foto")
            HStack(alignment: .center, spacing: 10) {
                Group {
                    if let photo {
                        Image(uiImage: photo).resizable().scaledToFill()
                            .overlay(alignment: .bottomLeading) {
                                Text("PORTADA").font(.system(size: 11, weight: .heavy)).foregroundStyle(Color.verde900)
                                    .padding(.horizontal, 8).frame(height: 22)
                                    .background(Color.white, in: Capsule()).padding(8)
                            }
                    } else {
                        BuddyIcon(name: .fotos, size: 28)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(hex: "E9EDE6"))
                            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color(hex: "B9B7AE"), style: StrokeStyle(lineWidth: 2, dash: [6, 5])))
                    }
                }
                .frame(width: 140, height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 20))
                VStack(alignment: .leading, spacing: 8) {
                    Button { showCapture = true } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "camera").font(.system(size: 15, weight: .semibold))
                            Text("Tomar foto").font(.system(size: 14, weight: .bold))
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16).frame(height: 44)
                        .background(Color.verde900, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    PhotosPicker(selection: $galleryItem, matching: .images) {
                        HStack(spacing: 8) {
                            BuddyIcon(name: .fotos, size: 18)
                            Text("Galería").font(.system(size: 14, weight: .bold)).foregroundStyle(Color.verde900)
                        }
                        .padding(.horizontal, 16).frame(height: 44)
                        .background(Color.white, in: Capsule())
                    }
                }
            }
        }
    }

    private var preview: some View {
        let shown = name.trimmingCharacters(in: .whitespaces)
        return VStack(alignment: .leading, spacing: 10) {
            ProductEyebrow(text: "Así lo verán en tu ficha")
            HStack(spacing: 12) {
                Group {
                    if let photo { Image(uiImage: photo).resizable().scaledToFill() } else { Color.paleSage }
                }
                .frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 6) {
                    Text(shown.isEmpty ? "Nombre del servicio" : shown).font(.system(size: 16, weight: .heavy))
                        .foregroundStyle(Color.verde900).lineLimit(2)
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 0) {
                            if let v = priceValue {
                                Text("S/ " + String(format: "%.2f", v)).font(.system(size: 15, weight: .heavy)).foregroundStyle(Color.verde900)
                            }
                            Text(unit).font(.system(size: 11)).foregroundStyle(Color.inkMuted)
                        }
                        Spacer(minLength: 4)
                        Text("Pedir reserva").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.white)
                            .padding(.horizontal, 12).frame(height: 34)
                            .background(Color.verde900, in: Capsule())
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
            .shadow(color: .black.opacity(0.05), radius: 5, y: 2)
        }
    }

    /// Igual que «Nuevo producto»: producto activo, una presentación (1 «por persona»/«por grupo»)
    /// y la foto en esa presentación.
    private func publish() async {
        guard let p = priceValue else { return }
        errorText = nil
        busy = true
        defer { busy = false }
        do {
            let productId: String
            if let id = createdProductId { productId = id } else {
                productId = try await FincasAuth.createProduct(farmId: farmId, name: name.trimmingCharacters(in: .whitespaces),
                                                               description: desc.trimmingCharacters(in: .whitespacesAndNewlines), key: productKey)
                createdProductId = productId
                try await FincasAuth.updateProduct(farmId: farmId, productId: productId, fields: ["status": "active"])
            }
            let presId: String
            if let id = createdPresId { presId = id } else {
                guard let id = try await FincasAuth.createPresentation(
                    farmId: farmId, productId: productId,
                    fields: ["packSize": 1, "unit": unit, "price": (p * 100).rounded() / 100, "visible": true],
                    key: presKey) else {
                    errorText = "No recibimos el precio del servicio. Revisa tu lista."
                    return
                }
                presId = id
                createdPresId = id
            }
            if let img = photo, let jpg = img.limitedToMaxDimension(1600).jpegData(compressionQuality: 0.8) {
                _ = try await FincasAuth.uploadPresentationPhoto(farmId: farmId, productId: productId, presentationId: presId,
                                                                  jpeg: jpg, key: photoKey)
            }
            Haptic.success()
            NotificationCenter.default.post(name: .fincasProductsChanged, object: farmId)
            refreshInicioAfterOwnerChange("servicio nuevo")
            if let onDone { onDone() } else { dismiss() }
        } catch {
            errorText = error.localizedDescription
        }
    }
}
