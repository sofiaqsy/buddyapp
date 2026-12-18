import SwiftUI
import MapKit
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
    /// true = el panel de edición de siempre (el lápiz de la ficha); false = la ficha
    /// del negocio a pantalla completa, como la ven los viajeros (Keyla, 2 Dic 2026).
    var editsInPanel: Bool = false
    @State private var destinationId: String?
    @State private var resolved = false

    var body: some View {
        if !editsInPanel, let card = APIPlaceCard.minimal(id: route.spotId, name: route.name, category: nil,
                                                          coverUrl: OwnerPhotoStore.shared.cover(route.spotId.lowercased()),
                                                          lat: route.noPlace ? nil : route.lat, lng: route.noPlace ? nil : route.lng,
                                                          destinationId: route.destinationId) {
            BusinessPageView(card: card, ownerRoute: route)
                .environment(\.businessEdit, BusinessEditContext(businessId: route.businessId,
                                                                 locationId: route.locationId, spotId: route.spotId))
        } else if route.noPlace {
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
                    Image(systemName: "plus").buddyFont(20, .light).foregroundStyle(Color.brand)
                    Text(title).buddyFont(11).foregroundStyle(Color.inkMuted)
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
    RouteStore.refreshAllAfterOwnerChange()
    Task { await SpotsStore.shared.refreshSameArea(reason: reason) }
}

// MARK: – Fotos antes de tener ubicación
// Las fotos se guardan en una ubicación. Sin ubicación, el dueño igual puede
// elegirlas: quedan en el teléfono y se suben solas cuando guarda la primera
// ubicación (Keyla, 2 Dic 2026).
@MainActor
final class PendingOwnerPhotos: ObservableObject {
    static let shared = PendingOwnerPhotos()
    @Published private(set) var byBusiness: [String: [URL]] = [:]
    private var flushing: Set<String> = []

    private func dir(_ businessId: String) -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("pending-owner-photos/\(businessId)", isDirectory: true)
    }

    func list(_ businessId: String) -> [URL] {
        if let l = byBusiness[businessId] { return l }
        guard let d = dir(businessId),
              let files = try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: [.creationDateKey]) else { return [] }
        // Solo se lee del disco; la lista publicada la cambian add/remove
        // (antes una lectura vacía pisaba la foto recién agregada).
        return files.filter { $0.pathExtension == "jpg" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func add(_ businessId: String, images: [Data]) {
        guard let d = dir(businessId) else { return }
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var l = list(businessId)
        for data in images {
            let name = "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(6)).jpg"
            let url = d.appendingPathComponent(name)
            if (try? data.write(to: url, options: .atomic)) != nil { l.append(url) }
        }
        byBusiness[businessId] = l
        Haptic.success()
    }

    /// La portada es la primera foto: se renombra para quedar delante.
    func makeCover(_ businessId: String, _ url: URL) {
        let l = list(businessId)
        guard let first = l.first, first != url else { return }
        let dest = url.deletingLastPathComponent().appendingPathComponent("0" + first.lastPathComponent)
        guard (try? FileManager.default.moveItem(at: url, to: dest)) != nil else { return }
        byBusiness[businessId] = [dest] + l.filter { $0 != url }
    }

    func remove(_ businessId: String, _ url: URL) {
        try? FileManager.default.removeItem(at: url)
        byBusiness[businessId] = list(businessId).filter { $0 != url }
    }

    /// Al aprobarse, el negocio cambia de id («pending-…» → id del servidor):
    /// las fotos guardadas pasan al nuevo id para que se suban (Keyla, 4 Dec 2026).
    func move(from old: String, to new: String) {
        guard old != new, let src = dir(old), let dst = dir(new),
              FileManager.default.fileExists(atPath: src.path) else { return }
        try? FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
        for url in list(old) {
            try? FileManager.default.moveItem(at: url, to: dst.appendingPathComponent(url.lastPathComponent))
        }
        try? FileManager.default.removeItem(at: src)
        byBusiness[old] = nil
        byBusiness[new] = nil
        byBusiness[new] = list(new)
    }

    /// Sube las fotos guardadas a la primera ubicación y las borra del teléfono.
    func flush(_ ctx: BusinessEditContext) async {
        let files = list(ctx.businessId)
        guard !files.isEmpty, !flushing.contains(ctx.businessId) else { return }
        flushing.insert(ctx.businessId); defer { flushing.remove(ctx.businessId) }
        await OwnerPhotoStore.shared.load(ctx.spotId)
        for url in files {
            guard let data = try? Data(contentsOf: url) else { remove(ctx.businessId, url); continue }
            let before = OwnerPhotoStore.shared.photos(ctx.spotId).count
            await OwnerPhotoStore.shared.add(ctx, images: [data])
            // Solo se borra del teléfono si de verdad subió.
            if OwnerPhotoStore.shared.photos(ctx.spotId).count > before { remove(ctx.businessId, url) }
            else { dlog("🏪 [PendingPhotos] no subió \(url.lastPathComponent) — queda para después"); break }
        }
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
    /// Ya llegó la lista de este lugar (aunque esté vacía).
    func isLoaded(_ spotId: String) -> Bool { bySpot[spotId] != nil }

    /// Foto del negocio para Conexiones y el chat: la que vino del servidor, si no la
    /// portada del dueño, si no la portada de la tarjeta en memoria (2 Dic 2026).
    func businessPhoto(spotId: String?, given: String?) -> String? {
        if let given, !given.isEmpty { return given }
        guard let spotId else { return nil }
        let id = spotId.lowercased()
        if let c = cover(spotId) ?? cover(id) { return c }
        return SpotsStore.shared.spots.first { $0.id.lowercased() == id }?.coverUrl
    }

    /// Una sola lectura por lugar mientras dura la app.
    private var requested: Set<String> = []
    func loadIfNeeded(_ spotId: String) async {
        guard bySpot[spotId] == nil, requested.insert(spotId).inserted else { return }
        await load(spotId)
    }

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
                        Image(systemName: "plus").buddyFont(13, .semibold).foregroundStyle(Color.brand)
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
                            Image(systemName: "xmark").buddyFont(10, .bold).foregroundStyle(Color.brand)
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
        .tracksScreen(.newProduct)
        .keyboardDoneBar()
        .safeAreaInset(edge: .bottom, spacing: 0) { VStack(spacing: 0) {
            ProductBottomBar(hint: bottomHint,
                             title: step == .photo ? "Siguiente" : (existing == nil ? (isService ? "Publicar servicio" : "Publicar producto") : "Agregar presentación"),
                             enabled: canGoOn, busy: busy) {
                focus = nil
                switch step {
                case .photo: step = .details
                case .details: Task { await create() }
                }
            }
        }.liftsAboveKeyboard() }
        .background(Color.lienzo)
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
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
            Text("\(step.rawValue)/2").buddyFont(13, .bold).foregroundStyle(Color.inkMuted)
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
                .buddyFont(28, .heavy).tracking(-0.7).foregroundStyle(Color.verde900)
                .accessibilityAddTraits(.isHeader)
            Text("Empieza con una foto. Es lo primero que ven los viajeros.")
                .buddyFont(14).foregroundStyle(Color.inkMuted)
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
                    Text("Agrega una foto").buddyFont(15, .bold).foregroundStyle(Color.verde900)
                }
                Spacer(minLength: 0).frame(maxHeight: photo == nil ? 0 : .infinity)
                HStack(spacing: 10) {
                    Button { showCapture = true } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "camera").buddyFont(16, .semibold)
                            Text(photo == nil ? "Tomar foto" : "Otra foto").buddyFont(14, .bold)
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 18).frame(height: 46)
                        .background(Color.verde900, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    PhotosPicker(selection: $galleryItem, matching: .images) {
                        HStack(spacing: 8) {
                            BuddyIcon(name: .fotos, size: 18)
                            Text("Galería").buddyFont(14, .bold).foregroundStyle(Color.verde900)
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
            Text("Para una buena foto").buddyFont(13, .heavy).foregroundStyle(Color.verde900)
            ForEach(["Con luz natural, cerca de una ventana", "El producto completo y con su etiqueta",
                     "Fondo simple: una mesa, madera o tela"], id: \.self) { t in
                HStack(spacing: 8) {
                    BuddyIcon(name: .listo, size: 16, color: .success)
                    Text(t).buddyFont(13).foregroundStyle(Color.verde900)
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
            Text(title).buddyFont(28, .heavy).tracking(-0.7).foregroundStyle(Color.verde900)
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
                Image(systemName: "arrow.triangle.2.circlepath").buddyFont(16, .semibold)
                    .foregroundStyle(Color.verde900)
                    .frame(width: 56, height: 56)
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color(hex: "B9B7AE"), style: StrokeStyle(lineWidth: 2, dash: [5, 4])))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cambiar foto")
        }
        if existing == nil {
            VStack(alignment: .leading, spacing: 8) {
                Text("Nombre").buddyFont(14, .heavy).foregroundStyle(Color.verde900)
                TextField(isService ? "Ej. Paseo en bote" : "Ej. Café tostado blend", text: $name)
                    .focused($focus, equals: .name)
                    .buddyFont(15).foregroundStyle(Color.verde900)
                    .productField(focused: focus == .name)
            }
        }
        // Sin «Categoría» ni «Tipo»: el servidor aún no los guarda (Keyla, 2 Dic 2026).
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(existing == nil ? "Primera presentación" : "Presentación").buddyFont(14, .heavy).foregroundStyle(Color.verde900)
                Text(isService ? "Cómo cobras y cuánto cuesta. Luego puedes agregar otras opciones."
                               : "El tamaño y precio que más vendes. Luego puedes agregar otros (ej. 500 g, 1 kg).")
                    .buddyFont(12).foregroundStyle(Color.inkMuted)
            }
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(OfferUnits.isService(unit) ? "Cobro" : "Cantidad").buddyFont(12, .bold).foregroundStyle(Color.inkMuted)
                    HStack(spacing: 0) {
                        // «por grupo» pide cuántas personas entran (asientos del paquete).
                        if !OfferUnits.isService(unit) || unit == "por grupo" {
                            TextField(unit == "por grupo" ? "4" : "250", text: $size).decimalInput($size)
                                .focused($focus, equals: .size)
                                .buddyFont(16, .bold).foregroundStyle(Color.verde900)
                                .padding(.horizontal, 14)
                        }
                        Menu {
                            OfferUnitMenuItems(isService: isService) { u in
                                unit = u
                                if u == "por grupo" { size = "" }
                                else if OfferUnits.isService(u) { size = "1" }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(unit).buddyFont(14, .bold).foregroundStyle(Color.verde900).lineLimit(1)
                                Image(systemName: "chevron.down").buddyFont(10, .bold).foregroundStyle(Color.verde900)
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
                    if unit == "por grupo" {
                        Text("¿Cuántas personas entran? Ej. 4 asientos.")
                            .buddyFont(12).foregroundStyle(Color.inkMuted)
                    }
                }
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Precio").buddyFont(12, .bold).foregroundStyle(Color.inkMuted)
                    HStack(spacing: 6) {
                        Text("S/").buddyFont(15, .heavy).foregroundStyle(Color.inkMuted)
                        TextField("12.00", text: $price).decimalInput($price)
                            .focused($focus, equals: .price)
                            .buddyFont(16, .heavy).foregroundStyle(Color.verde900)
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
        let label = unit == "por grupo" ? ((number(size) ?? 1) > 1 ? "por grupo de \(size)" : unit)
            : OfferUnits.isService(unit) ? unit : (size.isEmpty ? "" : "\(size) \(unit)")
        return VStack(alignment: .leading, spacing: 10) {
            ProductEyebrow(text: "Así lo verán en tu ficha")
            HStack(spacing: 12) {
                Group {
                    if let photo { Image(uiImage: photo).resizable().scaledToFill() } else { Color.paleSage }
                }
                .frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 3) {
                    Text(shownName).buddyFont(16, .heavy).foregroundStyle(Color.verde900).lineLimit(2)
                    if !label.isEmpty { Text(label).buddyFont(13).foregroundStyle(Color.inkMuted) }
                    if let v = number(price) {
                        Text(BuddyFormat.price(v)).buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("Pedir").buddyFont(12, .bold).foregroundStyle(Color.white)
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
            .frame(maxWidth: .infinity).frame(minHeight: 52)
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


/// Productos y servicios (Keyla, 29 Nov 2026): un negocio de servicios (transporte,
/// guías, hospedaje, recreo) cobra "por noche", "por persona"… en vez de g o kg.
/// La unidad se guarda tal cual ("por noche"); con cantidad 1 la etiqueta es solo la unidad.
enum OfferUnits {
    static let product = ["g", "kg", "ml", "L", "unidad"]
    static let service = ["por persona", "por grupo", "por noche", "por día", "por hora", "por recorrido", "por viaje"]
    static func isService(_ unit: String) -> Bool { unit.hasPrefix("por ") }
    /// «por grupo» con tamaño mayor a 1: cuántos asientos o personas entran.
    static func groupSeats(_ p: FincasProduct.Presentation) -> Int? {
        guard p.unit == "por grupo", let n = p.packSize, n > 1 else { return nil }
        return Int(n)
    }
    /// Tope de personas al reservar: los asientos de este precio, si no el mayor
    /// grupo visible del mismo servicio, si no 50.
    static func maxPeople(for pres: FincasProduct.Presentation, in all: [FincasProduct.Presentation]) -> Int {
        if let n = groupSeats(pres) { return n }
        return all.filter { $0.visible != false }.compactMap(groupSeats).max() ?? 50
    }
    /// «Por viaje» o «por grupo»: un solo precio, no se multiplica por las personas.
    static func chargesOnce(_ unit: String?) -> Bool { ["por viaje", "por grupo"].contains(unit ?? "") }
    /// El tamaño que se guarda: «por grupo» sus asientos, los demás cobros 1, un producto
    /// su cantidad. nil = falta o no vale. Antes todo cobro guardaba 1 (Keyla, 17 Dic 2026).
    static func savedSize(unit: String, typed: Double?) -> Double? {
        if isService(unit) && unit != "por grupo" { return 1 }
        guard let n = typed, n > 0 else { return nil }
        return unit == "por grupo" ? (n >= 1 && n == n.rounded() ? n : nil) : n
    }
    /// Lo que sale en las listas. «Por persona» y «por grupo» son formas de cobrar el mismo
    /// servicio, no presentaciones: sale una vez, con el precio más bajo (Keyla, 17 Dic 2026).
    static func listed(_ all: [FincasProduct.Presentation]) -> [FincasProduct.Presentation] {
        let shown = all.filter { $0.visible != false }
        guard shown.count > 1, shown.allSatisfy({ isService($0.unit ?? "") }) else { return shown }
        return shown.min { ($0.price ?? .infinity) < ($1.price ?? .infinity) }.map { [$0] } ?? []
    }
    static func isTransport(_ category: String?) -> Bool {
        (category ?? "").localizedCaseInsensitiveContains("transport")
    }
    /// «Grupo de 4: S/ 140» bajo el precio por persona; nil si el grupo no existe o ya es el precio mostrado.
    static func groupLine(_ all: [FincasProduct.Presentation], shown: FincasProduct.Presentation?, label: String? = nil) -> String? {
        let groups = all.filter { $0.visible != false && $0.id != shown?.id && groupSeats($0) != nil && $0.price != nil }
        guard let g = groups.min(by: { $0.price! < $1.price! }), let n = groupSeats(g) else { return nil }
        if let label { return "\(label) \(BuddyFormat.priceShort(g.price!))" }
        return "Grupo de \(n): \(BuddyFormat.priceShort(g.price!))"
    }
    /// Título para elegir entre los precios de un servicio (Keyla, 17 Dic 2026).
    static func choiceTitle(category: String?) -> String {
        isTransport(category) ? "¿Cómo quieres ir?" : "Elige una opción"
    }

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
                Text(label).buddyFont(15, .bold).foregroundStyle(Color.verde900)
                if hidden { Text("Oculta").buddyFont(13).foregroundStyle(Color.inkMuted) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if soldOut { SoldOutChip() }
            if let price {
                Text(BuddyFormat.price(price)).buddyFont(15, .heavy)
                    .foregroundStyle(Color.verde900).opacity(soldOut || hidden ? 0.5 : 1)
                    .lineLimit(1).fixedSize()
            }
            Image(systemName: "chevron.right").buddyFont(13, .semibold).foregroundStyle(Color.inkMuted)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

struct SoldOutChip: View {
    var body: some View {
        Text("Agotado").buddyFont(11, .bold).foregroundStyle(Color.terracota600)
            .padding(.horizontal, 8).frame(height: 22)
            .background(Color.terracota50, in: Capsule())
    }
}

/// Texto pequeño en mayúsculas, color terracota (encabezados de los tableros).
struct ProductEyebrow: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).buddyFont(11, .bold).tracking(1.2).foregroundStyle(Color.terracota600)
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
                Text(hint).buddyFont(12).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
            }
            Button(action: action) {
                HStack(spacing: 8) {
                    if busy { ProgressView().tint(.white) }
                    Text(title).buddyFont(16, .bold)
                }
                .frame(maxWidth: .infinity).frame(minHeight: 52)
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
        .liftAboveKeyboard()
    }
}

/// Sube la barra lo justo para que el teclado no la tape. Algunas pantallas
/// (dentro del paginador de pestañas) no reciben el ajuste automático del
/// teclado y «Guardar cambios» quedaba detrás (Keyla, 2 Dic 2026). Donde iOS
/// ya la sube, el solape es 0 y no cambia nada.
private struct LiftAboveKeyboard: ViewModifier {
    @State private var keyboardTop: CGFloat = .infinity
    @State private var barBottom: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { barBottom = $0 }
            .offset(y: -max(0, barBottom - keyboardTop))
            .animation(.easeOut(duration: 0.25), value: keyboardTop)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
                guard let end = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                let screenH = UIScreen.main.bounds.height
                keyboardTop = end.minY >= screenH ? .infinity : end.minY
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardTop = .infinity
            }
    }
}

extension View {
    func liftAboveKeyboard() -> some View { modifier(LiftAboveKeyboard()) }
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
                    Text("¿Qué vas a ofrecer?").buddyFont(28, .heavy).tracking(-0.7)
                        .foregroundStyle(Color.verde900).accessibilityAddTraits(.isHeader)
                    Text("Elige uno. Así te pedimos solo los datos que necesitas.")
                        .buddyFont(14).foregroundStyle(Color.inkMuted)
                }
                .padding(.top, 4)
                card(.product, icon: .productos, title: "Producto", text: "Algo que el viajero compra y se lleva.",
                     examples: ["Café", "Miel", "Artesanía", "Ropa"])
                card(.service, icon: .eventos, title: "Servicio",
                     text: "Una experiencia con fecha y hora. El viajero te pide una reserva.",
                     examples: ["Tour", "Cata", "Taller", "Hospedaje", "Transporte"])
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle").buddyFont(16, .semibold).foregroundStyle(Color.verde900)
                    Text("En los dos casos, el viajero te escribe por chat y el pago lo coordinan directamente contigo.")
                        .buddyFont(13).foregroundStyle(Color.verde900)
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
            case .product: NewProductFlow(farmId: farmId, forceProduct: true, onDone: finish)
            case .service: NewServiceView(farmId: farmId, onDone: finish)
            }
        }
    }

    /// Al publicar se vuelve a la lista. Primero se cierra la pantalla de arriba (producto o
    /// servicio) y después esta: si esta se cierra con otra encima, iOS no hace nada y la
    /// pantalla de publicar se quedaba abierta (Keyla, 2 Dic 2026).
    private func finish() {
        kind = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { dismiss() }
    }

    private func card(_ k: Kind, icon: BuddyIconName, title: String, text: String, examples: [String]) -> some View {
        Button { kind = k } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    BuddyIcon(name: icon, size: 28)
                        .frame(width: 56, height: 56).background(Color.paleSage, in: RoundedRectangle(cornerRadius: 18))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).buddyFont(18, .heavy).foregroundStyle(Color.verde900)
                        Text(text).buddyFont(13).foregroundStyle(Color.inkMuted)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").buddyFont(14, .semibold).foregroundStyle(Color.inkMuted)
                }
                FlowLayout(spacing: 6) {
                    ForEach(examples, id: \.self) { e in
                        Text(e).buddyFont(12, .semibold).foregroundStyle(Color.verde900)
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
    /// «Por grupo»: cuántas personas o asientos entran (Keyla, 12 Dic 2026).
    @State private var seats = ""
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
    // La foto es obligatoria, como en los productos (Keyla, 4 Dic 2026).
    private var canPublish: Bool { photo != nil && !name.trimmingCharacters(in: .whitespaces).isEmpty && (priceValue ?? -1) >= 0 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                CircleBackButton { dismiss() }
                VStack(alignment: .leading, spacing: 1) {
                    ProductEyebrow(text: "Nuevo servicio")
                    Text("Tour o experiencia").buddyFont(16, .heavy).foregroundStyle(Color.verde900)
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
                            .buddyFont(15).foregroundStyle(Color.verde900)
                            .productField(focused: focus == .name)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        label("Precio")
                        HStack(spacing: 10) {
                            HStack(spacing: 8) {
                                Text("S/").buddyFont(16, .heavy).foregroundStyle(Color.inkMuted)
                                TextField("35.00", text: $price).decimalInput($price)
                                    .focused($focus, equals: .price)
                                    .buddyFont(17, .heavy).foregroundStyle(Color.verde900)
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
                        if unit == "por grupo" {
                            HStack(spacing: 10) {
                                TextField("4", text: $seats).keyboardType(.numberPad)
                                    .buddyFont(17, .heavy).foregroundStyle(Color.verde900)
                                    .frame(width: 60)
                                    .accessibilityLabel("Personas por grupo")
                                Text("personas por grupo (asientos)").buddyFont(14).foregroundStyle(Color.inkMuted)
                                Spacer(minLength: 0)
                            }
                            .productField(focused: false)
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        (Text("Descripción").font(.system(size: 14, weight: .heavy))
                         + Text(" (opcional)").font(.system(size: 14, weight: .medium)).foregroundColor(Color.inkMuted))
                            .foregroundStyle(Color.verde900)
                        TextField("Qué van a vivir, qué incluye y dónde se encuentran.", text: $desc, axis: .vertical)
                            .focused($focus, equals: .desc)
                            .lineLimit(3...6)
                            .buddyFont(15).foregroundStyle(Color.verde900)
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
        .tracksScreen(.newProduct)
        .keyboardDoneBar()
        .safeAreaInset(edge: .bottom, spacing: 0) { VStack(spacing: 0) {
            ProductBottomBar(hint: photo == nil ? "Agrega una foto para publicar" : nil,
                             title: "Publicar servicio", enabled: canPublish, busy: busy) {
                focus = nil
                Task { await publish() }
            }
        }.liftsAboveKeyboard() }
        .background(Color.lienzo)
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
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
        Text(t).buddyFont(14, .heavy).foregroundStyle(Color.verde900)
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
                                Text("PORTADA").buddyFont(11, .heavy).foregroundStyle(Color.verde900)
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
                            Image(systemName: "camera").buddyFont(15, .semibold)
                            Text("Tomar foto").buddyFont(14, .bold)
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16).frame(height: 44)
                        .background(Color.verde900, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    PhotosPicker(selection: $galleryItem, matching: .images) {
                        HStack(spacing: 8) {
                            BuddyIcon(name: .fotos, size: 18)
                            Text("Galería").buddyFont(14, .bold).foregroundStyle(Color.verde900)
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
                    Text(shown.isEmpty ? "Nombre del servicio" : shown).buddyFont(16, .heavy)
                        .foregroundStyle(Color.verde900).lineLimit(2)
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 0) {
                            if let v = priceValue {
                                Text(BuddyFormat.price(v)).buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                            }
                            Text(unit).buddyFont(11).foregroundStyle(Color.inkMuted)
                        }
                        Spacer(minLength: 4)
                        Text("Pedir reserva").buddyFont(12, .bold).foregroundStyle(Color.white)
                            .padding(.horizontal, 12).frame(height: 34)
                            .background(Color.verde700, in: Capsule())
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
                    fields: ["packSize": unit == "por grupo" ? max(1, Int(seats) ?? 1) : 1, "unit": unit, "price": (p * 100).rounded() / 100, "visible": true],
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

// MARK: - Detalle de producto y de servicio (tableros «Inicio · Detalle de un producto» y
// «Inicio · Detalle de un servicio», 2 Dic 2026). Se abre desde las filas de Inicio,
// la búsqueda y «Más de <negocio>»: siempre la misma pantalla.

struct ProductDetailRoute: Hashable {
    let card: APIPlaceCard
    let product: FincasProduct
    let presId: String?
}

/// Botón redondo blanco de 44 (Guardar, Compartir) sobre la foto.
private struct DetailCircle<Label: View>: View {
    @ViewBuilder let label: () -> Label
    var body: some View {
        label().frame(width: 44, height: 44)
            .background(Color.white, in: Circle())
            .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
    }
}

struct ProductDetailView: View {
    let route: ProductDetailRoute
    var autoOrder: Bool = false
    @State private var autoOrdered = false
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var saved = SavedProductsStore.shared
    @State private var presId: String?
    @State private var qty = 1
    @State private var photoIndex = 0
    @State private var viewer: PhotoSet?
    @State private var photoFrames = PhotoFrames()
    @State private var others: [FincasProduct] = []
    @State private var chatTarget: BusinessChatTarget?
    @State private var reserve: ServiceReserveRoute?
    @State private var sharing: ShareTarget?
    /// El negocio de este producto es de la persona que mira: no puede pedirse a sí misma
    /// (el servidor responde «Este es tu negocio»).
    private var ownBusinessId: String? {
        let spot = card.id.lowercased()
        return AccountStore.shared.businesses.first { b in
            (b.locations ?? []).contains { $0.spotId?.lowercased() == spot }
        }?.id
    }
    /// La foto ya subió bajo la hora: se pinta el fondo detrás de la barra de estado.
    @State private var photoGone = false
    struct PhotoSet: Identifiable { let id = UUID(); let photos: [String]; let start: Int; var zoom: String = "g" }

    private var product: FincasProduct { route.product }
    private var card: APIPlaceCard { route.card }
    private var shown: [FincasProduct.Presentation] { (product.presentations ?? []).filter { $0.visible != false } }
    private var selected: FincasProduct.Presentation? { shown.first { $0.id == presId } ?? shown.first }
    /// Servicio: cobra «por persona», «por noche»… o el negocio es de servicios.
    private var isService: Bool {
        (!shown.isEmpty && shown.allSatisfy { OfferUnits.isService($0.unit ?? "") })
            || HomeRowsView.isServiceCategory(card.category)
    }

    /// Foto del producto y las de cada presentación, sin repetir; la elegida primero.
    private var photos: [String] {
        var out: [String] = []
        var all: [String?] = []
        if let s = selected { all.append(s.photos?.first?.url ?? s.photoUrl) }
        all.append(product.coverUrl)
        for pr in shown { all += (pr.photos ?? []).map { Optional($0.url) }; all.append(pr.photoUrl) }
        for u in all { if let u, !u.isEmpty, !out.contains(u) { out.append(u) } }
        return out
    }

    private var total: Double? { selected?.price.map { $0 * Double(qty) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                gallery
                VStack(alignment: .leading, spacing: 24) {
                    titleBlock
                    // Transporte sin opciones: solo el precio por persona (Keyla, 17 Dic 2026).
                    if shown.count > 1 && !OfferUnits.isTransport(card.category) { presentationPicker }
                    if let d = product.description?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Descripción").buddyFont(17, .heavy).foregroundStyle(Color.verde900)
                                .accessibilityAddTraits(.isHeader)
                            Text(d).buddyFont(15).foregroundStyle(Color.verde900).lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    // Sin «¿Cómo lo consigues?», duración, horarios ni punto de encuentro: no hay datos aún
                    // (docs/apartalo-requisitos-productos.md y docs/plan-reservas-servicios.md).
                    sellerRow
                    if isService {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "info.circle").buddyFont(16, .semibold).foregroundStyle(Color.verde900)
                                .accessibilityHidden(true)
                            Text("Pides la reserva y el negocio la confirma por chat. Pagas directamente al negocio.")
                                .buddyFont(13).foregroundStyle(Color.verde900).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 16))
                    }
                    if !others.isEmpty { moreRow }
                }
                .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 24)
            }
        }
        .tracksScreen(.product)
        .ignoresSafeArea(edges: .top)
        // Fondo detrás de la hora cuando la foto ya pasó (Keyla, 2 Dic 2026).
        .overlay(alignment: .top) {
            Color.lienzo.frame(height: windowTopInset()).offset(y: -windowTopInset())
                .opacity(photoGone ? 1 : 0).animation(.easeInOut(duration: 0.15), value: photoGone)
                .allowsHitTesting(false)
        }
        // Volver, guardar y compartir quedan fijos arriba al desplazar (Keyla, 2 Dic 2026).
        .overlay(alignment: .top) { pinnedTopBar }
        .background(Color.lienzo.ignoresSafeArea())
        .edgeSwipeBack { dismiss() }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar.liftsAboveKeyboard() }
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .onAppear { if presId == nil { presId = route.presId ?? shown.first?.id } }
        .task { await loadOthers() }
        .onChange(of: presId) { _, _ in photoIndex = 0 }
        .fullScreenCover(item: Binding(get: { viewer }, set: { v in presentPhotoViewer { viewer = v } })) { v in
            // Igual que todas las fotos (Keyla, 3 Dic 2026): crece desde la foto tocada y,
            // al cerrar (X o deslizar hacia abajo), vuelve a la foto que se está viendo.
            PlacePhotoViewer(photos: v.photos, inicial: v.start,
                             onShowing: { n in if v.zoom == "g" { photoIndex = n } },
                             sourceFrame: { n in v.photos.indices.contains(n) ? photoFrames.source("\(v.zoom)|\(v.photos[n])") : nil },
                             landingChrome: AnyView(pinnedTopBar))
        }
        .navigationDestination(item: $chatTarget) { t in BusinessChatView(target: t, pushed: true) }
        .task {
            // Estados · «Pedir por chat»: una sola vez, y nunca en tu propio negocio.
            if autoOrder && !autoOrdered && ownBusinessId == nil { autoOrdered = true; openChat() }
        }
        .navigationDestination(item: $reserve) { r in ServiceReserveView(route: r) }
        .sheet(item: $sharing) { CompartirSheet(target: $0) }
    }


    /// Volver, guardar y compartir. El visor de fotos dibuja una copia que aparece al aterrizar la foto.
    /// «Compartir producto» (canvas, Keyla 4 Dic 2026): el producto, no la presentación elegida;
    /// «Desde» = la presentación disponible más barata; siempre dice quién lo vende.
    private var shareTarget: ShareTarget {
        let seller = readableBusinessName(card.name)
        let available = shown.filter { ($0.stock ?? 1) > 0 }.compactMap(\.price)
        let all = shown.compactMap(\.price)
        let from = (available.isEmpty ? all : available).min()
        let price = from.map { (Set(all).count > 1 ? "Desde " : "") + "S/ " + ($0 == $0.rounded() ? String(Int($0)) : String(format: "%.2f", $0)) }
        let n = shown.count
        return ShareTarget(kind: .producto, spotId: card.id, name: product.name,
                           eyebrow: [card.category ?? (isService ? "Servicio" : "Producto local"), seller].joined(separator: " · ").uppercased(),
                           subtitle: n > 1 ? "\(n) \(isService ? "opciones" : "presentaciones")" : (shown.first?.label ?? ""),
                           coverUrl: product.coverUrl, tags: [], photoCredit: seller,
                           price: price.map { available.isEmpty ? $0 + " · Agotado" : $0 }, seller: seller,
                           productId: product.id, isService: isService)
    }

    private var pinnedTopBar: some View {
                HStack {
                    CircleBackButton { dismiss() }
                    Spacer()
                    HStack(spacing: 10) {
                        if Session.isVerified { saveButton }
                        Button { sharing = shareTarget } label: {
                            DetailCircle { BuddyIcon(name: .compartir, size: 20, duotone: false) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Compartir")
                    }
                }
                .padding(.horizontal, 16).padding(.top, 4)
            }

    // MARK: Fotos

    /// En un servicio, «1 unidad» se lee «por unidad», como «por persona» (Keyla, 2 Dic 2026).
    private func priceUnit(_ label: String) -> String {
        guard isService, label.hasPrefix("1 ") else { return label }
        return "por " + label.dropFirst(2)
    }

    private var gallery: some View {
        let list = photos
        return VStack(spacing: 10) {
            ZStack {
                if list.isEmpty {
                    BuddyIcon(name: isService ? .eventos : .productos, size: 48)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paleSage)
                } else {
                    TabView(selection: $photoIndex) {
                        ForEach(Array(list.enumerated()), id: \.element) { i, u in
                            // Foto entera, con sus proporciones reales, sobre el gris del tablero (Keyla, 2 Dic 2026).
                            CachedImage(urlString: u) { img in img.resizable().scaledToFit() } placeholder: { Color.paleSage }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .photoFrame("g|\(u)", in: photoFrames, fit: true)
                                .padding(.top, 54)
                                .background(BlurredPhotoFill(url: u))
                                .contentShape(Rectangle())
                                .onTapGesture { presentPhotoViewer { viewer = PhotoSet(photos: list, start: i) } }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("Foto \(i + 1) de \(list.count)")
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAction { viewer = PhotoSet(photos: list, start: i) }
                                .tag(i)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }
            }
            .frame(height: 430)
            .background(Color(red: 0xED/255, green: 0xED/255, blue: 0xEA/255))
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 28, bottomTrailingRadius: 28))
            .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 140 } action: { photoGone = $0 }
            .overlay(alignment: .bottomTrailing) {
                // Sin botón «Ampliar» (Keyla, 2 Dic 2026): tocar la foto ya la abre en grande.
                if list.count > 1 {
                    Text("\(photoIndex + 1) / \(list.count)").buddyFont(12, .bold).foregroundStyle(.white)
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(Color.black.opacity(0.45), in: Capsule())
                        .padding(14)
                        // VoiceOver ya lo dice en cada foto («Foto 2 de 5»).
                        .accessibilityHidden(true)
                }
            }
            if !isService && list.count > 1 {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(list.prefix(5).enumerated()), id: \.element) { i, u in
                            Button { withAnimation { photoIndex = i } } label: {
                                CachedImage(urlString: u) { img in img.resizable().scaledToFill() } placeholder: { Color.paleSage }
                                    .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 12))
                                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(photoIndex == i ? Color.verde900 : .clear, lineWidth: 2))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Foto \(i + 1)")
                        }
                        if list.count > 5 {
                            Button { viewer = PhotoSet(photos: list, start: 5) } label: {
                                Text("+\(list.count - 5)").buddyFont(14, .bold).foregroundStyle(Color.verde900)
                                    .frame(width: 56, height: 56).background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Ver las \(list.count) fotos")
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var saveButton: some View {
        let on = saved.isSaved(product.id)
        return Button {
            Haptic.select()
            Task { _ = await saved.toggle(SavedProduct(product: product, pres: selected, spotId: card.id, businessName: card.name)) }
        } label: {
            DetailCircle {
                // Mismo icono de guardar que el resto de la app (marcador), lleno cuando está guardado.
                Image(systemName: on ? "bookmark.fill" : "bookmark").buddyFont(16, .semibold).foregroundStyle(Color.verde900)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Quitar de guardados" : "Guardar")
        .task { if !saved.loaded { await saved.load() } }
    }

    // MARK: Título y precio

    private var titleBlock: some View {
        let eyebrow = (isService ? ["Servicio", card.category, card.name] : [card.category, card.name])
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 6) {
            ProductEyebrow(text: eyebrow)
            Text(product.name).buddyFont(26, .heavy).tracking(-0.6).foregroundStyle(Color.verde900)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let s = selected {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let p = s.price {
                        Text(PlaceGuideDetailSheet.soles(p)).buddyFont(26, .heavy).foregroundStyle(Color.verde900)
                    }
                    if !s.label.isEmpty { Text(priceUnit(s.label)).buddyFont(15).foregroundStyle(Color.inkMuted) }
                }
                .padding(.top, 2)
            }
        }
    }

    /// «Elige una presentación»: cantidad y precio, como los cargó el negocio (sin stock).
    private var presentationPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isService ? OfferUnits.choiceTitle(category: card.category) : "Elige una presentación")
                    .buddyFont(17, .heavy).foregroundStyle(Color.verde900)
                    .accessibilityAddTraits(.isHeader)
                if !isService {
                    Text("Cantidad y precio, tal como los cargó el negocio.").buddyFont(13).foregroundStyle(Color.inkMuted)
                }
            }
            PriceOptionRows(options: shown, selectedId: selected?.id, isService: isService,
                            fallbackPhoto: product.coverUrl) { presId = $0 }
        }
    }

    // MARK: Negocio y más productos

    private var sellerRow: some View {
        NavigationLink(value: card) {
            HStack(spacing: 12) {
                CachedImage(urlString: card.coverUrl) { img in img.resizable().scaledToFill() } placeholder: {
                    BuddyIcon(name: .fincas, size: 24).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paleSage)
                }
                .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 2) {
                    Text(isService ? "Lo ofrece" : "Lo vende").buddyFont(12).foregroundStyle(Color.inkMuted)
                    Text(readableBusinessName(card.name)).buddyFont(16, .heavy).foregroundStyle(Color.verde900).lineLimit(1)
                    // «<categoría> · <ciudad>» con lo que ya trae la tarjeta (Keyla, 2 Dic 2026).
                    let sub = [card.category, card.destinationName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    if !sub.isEmpty {
                        Text(sub).buddyFont(12).foregroundStyle(Color.inkMuted).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").buddyFont(14, .semibold).foregroundStyle(Color.inkMuted)
                    .accessibilityHidden(true)
            }
            .padding(12)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(.pressable)
    }

    private var moreRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Más de \(readableBusinessName(card.name))").buddyFont(17, .heavy).foregroundStyle(Color.verde900)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(others) { p in
                        NavigationLink(value: ProductDetailRoute(card: card, product: p, presId: nil)) {
                            ProductCardFace(product: p, pres: (p.presentations ?? []).first { $0.visible != false }, side: 128)
                        }
                        .buttonStyle(.pressable)
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -20)
        }
    }

    private func loadOthers() async {
        guard others.isEmpty, let page = try? await APIClient.shared.fetchSpotProducts(spotId: card.id.lowercased()) else { return }
        others = page.items.filter { $0.id != product.id }
    }

    // MARK: Barra de abajo

    private var bottomBar: some View {
        VStack(spacing: 8) {
            // Inicio nunca muestra «Editar producto» (Keyla, 2 Dic 2026): se edita desde Negocio.
            // Si el producto es de tu negocio no se puede pedir a ti misma: solo el aviso.
            // Servicios: el dueño también ve «Pedir reserva»; la pantalla no deja enviarse una solicitud.
            if ownBusinessId != nil && !isService {
                Text("Es tu negocio: así lo ven los viajeros. Para editarlo, ve a Negocio.")
                    .buddyFont(13).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
            } else if isService {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 0) {
                        if let p = selected?.price {
                            Text(PlaceGuideDetailSheet.soles(p)).buddyFont(20, .heavy).foregroundStyle(Color.verde900)
                        }
                        if let u = selected?.label, !u.isEmpty {
                            Text(priceUnit(u)).buddyFont(12).foregroundStyle(Color.inkMuted)
                        }
                    }
                    Button {
                        if let s = selected { reserve = ServiceReserveRoute(card: card, product: product, pres: s) }
                    } label: {
                        Text("Pedir reserva").buddyFont(16, .bold).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(minHeight: 52)
                            .background(Color.verde700, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(selected == nil)
                }
            } else {
                HStack(spacing: 12) {
                    HStack(spacing: 0) {
                        Button { ScreenTime.shared.stepperTap(); if qty > 1 { qty -= 1 } } label: {
                            Image(systemName: "minus").buddyFont(14, .bold).frame(width: 44, height: 52)
                        }
                        .accessibilityLabel("Menos")
                        Text("\(qty)").buddyFont(16, .heavy).frame(minWidth: 22)
                        Button { ScreenTime.shared.stepperTap(); if qty < 99 { qty += 1 } } label: {
                            Image(systemName: "plus").buddyFont(14, .bold).frame(width: 44, height: 52)
                        }
                        .accessibilityLabel("Más")
                    }
                    .foregroundStyle(Color.verde900)
                    .background(Color.lienzo, in: Capsule())
                    // Un solo elemento para VoiceOver: desliza arriba o abajo para cambiar la cantidad.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Cantidad")
                    .accessibilityValue("\(qty)")
                    .accessibilityAdjustableAction { dir in
                        switch dir {
                        case .increment: if qty < 99 { qty += 1 }
                        case .decrement: if qty > 1 { qty -= 1 }
                        @unknown default: break
                        }
                    }
                    Button { openChat() } label: {
                        Text("Pedir por chat" + (total.map { " · " + BuddyFormat.price($0) } ?? ""))
                            .buddyFont(15, .bold).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity).frame(minHeight: 52)
                            .background(Color.verde900, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Text([selected?.label, "Coordinas la entrega por chat. Pagas directamente al negocio."].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .buddyFont(12).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
            }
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

    /// El mismo chat de «Preguntar», con la tarjeta del producto y un texto listo para enviar.
    private func openChat() {
        let s = selected
        let price = s?.price.map(BuddyFormat.price)
        let label = s?.label ?? ""
        // El detalle (cantidad, presentación, total) ya va en la tarjeta (Keyla, 4 Dic 2026).
        let msg = "Hola, me interesa este producto. ¿Está disponible?"
        let cover = s.flatMap { $0.photos?.first?.url ?? $0.photoUrl } ?? product.coverUrl
        chatTarget = BusinessChatTarget(
            spotId: card.id.lowercased(), title: card.name,
            // La tarjeta muestra el pedido: «2 × 250 g» y el total (Keyla, 2 Dic 2026).
            card: BizCard(kind: "product", title: product.name,
                          subtitle: qty > 1 ? "\(qty) × \(label.isEmpty ? "unidad" : label)" : (label.isEmpty ? nil : label),
                          price: total.map(BuddyFormat.price) ?? price, imageUrl: cover, productId: product.id),
            photoUrl: card.coverUrl, category: card.category, draft: msg)
    }
}

// MARK: - Pedir reserva (tablero «Inicio · Pedir reserva de un servicio», 2 Dic 2026)
// Pantalla completa (sin hojas, regla de Keyla). Hasta tener reservas, envía UN mensaje
// al chat del negocio con la solicitud (docs/plan-reservas-servicios.md).

struct ServiceReserveRoute: Hashable {
    let card: APIPlaceCard
    let product: FincasProduct
    let pres: FincasProduct.Presentation
    /// Solo desde «¿Necesitas transporte?»: ruta, ida y vuelta y regreso (tablero «Transporte · 1. Pedir reserva»).
    var trip: TransportTrip? = nil
}

struct TransportTrip: Hashable {
    let destination: String
    var pickup = "Plaza de Villa Rica"
    /// El lugar marcó «Sin señal de celular»: aviso para dejar el regreso acordado.
    var noSignal = false
}

/// Tablero «Pedir reserva (viajero)» 1 · Ruta y 1b · Tour (Keyla, 17 Dic 2026): textos y horas sugeridas.
enum TransportReserve {
    /// «Lima → Villa Rica» para una ruta; «Tour Oxapampa» para un tour.
    static func title(_ product: String) -> String {
        if let r = TransportRoutes.route(product) { return "\(r.from) → \(r.to)" }
        return TransportCard.shortName(product)
    }
    /// «Con Mashin · auto para 4» (ruta) o «Con Mashin · salida desde Villa Rica» (tour).
    static func subtitle(product: String, business: String, seats: Int?) -> String {
        if TransportRoutes.route(product) != nil {
            return "Con \(business)" + (seats.map { " · auto para \($0)" } ?? "")
        }
        return "Con \(business) · salida desde Villa Rica"
    }
    /// Solo «Mañana», «Tarde» o «Noche» (Keyla, 17 Dic 2026): el conductor confirma la hora exacta.
    /// La reserva guarda una hora de referencia porque el servidor pide HH:mm.
    static let periods: [(label: String, time: String)] = [("Mañana", "08:00"), ("Tarde", "14:00"), ("Noche", "20:00")]
    /// Ruta: de noche (como el tablero); tour: de mañana.
    static func defaultPeriod(product: String) -> String { TransportRoutes.route(product) != nil ? "20:00" : "08:00" }
    static func periodLabel(_ time: String) -> String? { periods.first { $0.time == time }?.label }
    /// «¿Necesitas transporte?» en un lugar de Villa Rica (Keyla, 17 Dic 2026): solo el tour de ese
    /// pueblo y servicios sin destino; fuera los tours a otros pueblos y los viajes «A → B».
    /// Si no queda nada, se muestra todo para no dejar la lista vacía.
    static func forPlace(_ offers: [TransportOffer], town: String) -> [TransportOffer] {
        let key = town.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        let kept = offers.filter { o in
            let name = o.product.name
            if TransportRoutes.route(name) != nil { return false }
            let short = TransportCard.shortName(name).lowercased().folding(options: .diacriticInsensitive, locale: nil)
            guard short.hasPrefix("tour ") else { return true }
            return short.dropFirst(5) == Substring(key)
        }
        return kept.isEmpty ? offers : kept
    }

    /// Asientos de un auto cuando el negocio no cargó un precio por grupo.
    static let defaultSeats = 4
    /// Auto completo comes pre-selected when the whole car costs less than S/ 200.
    static func prefersWholeCar(carPrice: Double) -> Bool { carPrice > 0 && carPrice < 200 }
    /// El precio que compra el auto completo: el elegido si ya cobra una vez («por viaje» o «por grupo»);
    /// si no, otro precio del mismo servicio que cobre una vez; nil = se cobran todos los asientos.
    /// Un precio «por viaje» es del auto, no de un asiento (Keyla, 17 Dic 2026).
    static func carPres(_ all: [FincasProduct.Presentation], chosen: FincasProduct.Presentation) -> FincasProduct.Presentation? {
        if OfferUnits.chargesOnce(chosen.unit) { return chosen }
        return all.first { $0.visible != false && $0.price != nil && OfferUnits.chargesOnce($0.unit) }
    }
    /// El precio por persona o asiento para compartir el auto; nil si el servicio solo vende el auto completo.
    static func sharePres(_ all: [FincasProduct.Presentation], chosen: FincasProduct.Presentation) -> FincasProduct.Presentation? {
        if !OfferUnits.chargesOnce(chosen.unit) { return chosen }
        return all.first { $0.visible != false && $0.price != nil && !OfferUnits.chargesOnce($0.unit) }
    }
    /// Precio del auto completo: su precio «por viaje» o «por grupo»; si no, todos los asientos.
    static func carPrice(_ all: [FincasProduct.Presentation], chosen: FincasProduct.Presentation, seats: Int) -> Double {
        carPres(all, chosen: chosen)?.price ?? (chosen.price ?? 0) * Double(seats)
    }

    /// «2 asientos × S/ 150» / «3 personas × S/ 75»; nil si el precio no se multiplica.
    static func breakdown(people: Int, seats: Bool, unitPrice: Double, chargesOnce: Bool) -> String? {
        guard !chargesOnce else { return nil }
        let what = seats ? (people == 1 ? "asiento" : "asientos") : (people == 1 ? "persona" : "personas")
        return "\(people) \(what) × \(BuddyFormat.priceShort(unitPrice))"
    }
}

struct ServiceReserveView: View {
    let route: ServiceReserveRoute
    @Environment(\.dismiss) private var dismiss
    @State private var day = 0
    @State private var time = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var people = 1
    /// Desde «¿Necesitas transporte?» el servicio sale una vez: el precio se elige aquí.
    @State private var presId: String?
    private var options: [FincasProduct.Presentation] { (route.product.presentations ?? []).filter { $0.visible != false && $0.price != nil } }
    /// La elección del auto cambia el precio: compartir usa el de persona; el auto, el suyo
    /// (o el de persona × asientos). Sin elección, el precio elegido.
    private var pres: FincasProduct.Presentation {
        if let share = sharePres { return wholeCar ? (carPres ?? share) : share }
        return options.first { $0.id == presId } ?? route.pres
    }
    @State private var chatTarget: BusinessChatTarget?
    @State private var pickup = ""
    @State private var roundTrip = false
    @State private var returnTime = Calendar.current.date(bySettingHour: 16, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var note = ""
    @State private var pickingPickup = false
    @State private var detail: ProductDetailRoute?
    /// Hora sugerida elegida («08:00»); nil = «Otra hora» con el reloj.
    @State private var timeChoice: String?
    @State private var choseTime = false

    /// Transporte abierto desde Inicio o la ficha (sin «¿Necesitas transporte?»): diseño
    /// «Pedir reserva (viajero)». El viaje desde un lugar turístico sigue con su propia ruta.
    private var transportMode: Bool { route.trip == nil && OfferUnits.isTransport(route.card.category) }
    private var ownService: Bool {
        AccountStore.shared.businesses.contains { b in
            (b.locations ?? []).contains { $0.spotId?.lowercased() == route.card.id.lowercased() }
        }
    }
    private var isRoute: Bool { TransportRoutes.route(route.product.name) != nil }
    private var groupSeats: Int? { (route.product.presentations ?? []).filter { $0.visible != false }.compactMap(OfferUnits.groupSeats).max() }

    private var perPerson: Bool { pres.unit == "por persona" }
    /// Asientos: un precio «por grupo» con tamaño N (ej. paquete de 4 asientos)
    /// limita a N personas, también al pedir por persona el mismo servicio
    /// (Keyla, 12 Dic 2026). Sin grupo, el tope de siempre: 50.
    private var maxPeople: Int {
        if transportMode { return carSeats }
        return OfferUnits.maxPeople(for: pres, in: route.product.presentations ?? [])
    }
    private var unitPrice: Double { pres.price ?? 0 }
    /// Transporte «por viaje» o «por grupo»: el precio no se multiplica por las personas.
    private var perTrip: Bool { OfferUnits.chargesOnce(pres.unit) }
    private var trips: Int { route.trip != nil && roundTrip ? 2 : 1 }
    private var total: Double {
        if takesWholeCar { return carPrice * Double(trips) }
        return unitPrice * Double(perTrip ? 1 : people) * Double(trips)
    }
    /// «Auto completo» o «Compartir el auto» (Keyla, 17 Dic 2026).
    @State private var wholeCar = false
    @State private var didPreselect = false
    /// «¿Cómo quieres ir?» solo si el servicio tiene los dos precios: uno por persona o asiento y otro
    /// que compra el auto (o todos sus asientos). Un servicio solo «por viaje» (un taxi) no pregunta:
    /// su precio ya es el del auto (Keyla, 17 Dic 2026).
    private var sharePres: FincasProduct.Presentation? {
        transportMode ? TransportReserve.sharePres(route.product.presentations ?? [], chosen: route.pres) : nil
    }
    private var carPres: FincasProduct.Presentation? { TransportReserve.carPres(route.product.presentations ?? [], chosen: route.pres) }
    private var takesWholeCar: Bool { sharePres != nil && wholeCar }
    /// Con el auto completo se envían todos sus asientos.
    private var sentPeople: Int { takesWholeCar ? carSeats : people }
    private var carSeats: Int { groupSeats ?? TransportReserve.defaultSeats }
    private var carPrice: Double {
        TransportReserve.carPrice(route.product.presentations ?? [], chosen: route.pres, seats: carSeats)
    }
    /// Transporte: siempre «Personas» (tablero refinado). También con precio por persona, por grupo
    /// o por viaje: ahí «2 unidades» no cambiaba el total y confundía (Keyla, 17 Dic 2026).
    private var countsPeople: Bool { perPerson || perTrip || route.trip != nil }
    private var qtyLabel: String { countsPeople ? "Personas" : "Cantidad" }
    private var qtyText: String {
        countsPeople ? (people == 1 ? "1 persona" : "\(people) personas") : (people == 1 ? "1 unidad" : "\(people) unidades")
    }
    /// «Ida y vuelta · 2 × S/ 15 × 2 viajes»: cómo se llega al total.
    private var breakdown: String? {
        guard route.trip != nil else { return nil }
        var parts = [PlaceGuideDetailSheet.soles(unitPrice)]
        if !perTrip { parts.insert("\(people)", at: 0) }
        if trips == 2 { parts.append("2 viajes") }
        return (roundTrip ? "Ida y vuelta" : "Solo ida") + " · " + parts.joined(separator: " × ")
    }
    /// Desde mañana, como el tablero: el mismo día suele ser tarde para confirmar.
    /// Se calcula una vez al abrir la pantalla, no en cada render.
    @State private var days = DayStrip.next14()
    /// Un DateFormatter por patrón, creado una sola vez (crear uno es caro).
    private static var formatters: [String: DateFormatter] = [:]
    private func fmt(_ d: Date, _ f: String) -> String {
        if let df = Self.formatters[f] { return df.string(from: d) }
        let df = DateFormatter(); df.locale = Locale(identifier: "es_PE"); df.dateFormat = f
        Self.formatters[f] = df
        return df.string(from: d)
    }
    private func dayName(_ d: Date) -> String {
        let s = fmt(d, "EEE").replacingOccurrences(of: ".", with: "")
        return s.prefix(1).uppercased() + s.dropFirst()
    }
    private var timeText: String { timeChoice.flatMap(TransportReserve.periodLabel) ?? fmt(time, "H:mm") }
    private var returnText: String { fmt(returnTime, "H:mm") }
    private var dayText: String { "\(dayName(days[day])) \(fmt(days[day], "d"))" }
    private var summary: String {
        if takesWholeCar { return "Auto completo · \(carSeats) asientos" }
        if transportMode, let b = TransportReserve.breakdown(people: people, seats: isRoute, unitPrice: unitPrice, chargesOnce: perTrip) { return b }
        return [dayText, timeText, qtyText].joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 14) {
                    CircleBackButton { dismiss() }
                    VStack(alignment: .leading, spacing: 2) {
                        if transportMode {
                            ProductEyebrow(text: "Pedir reserva")
                            Text(TransportReserve.title(route.product.name)).buddyFont(26, .heavy).tracking(-0.6).foregroundStyle(Color.verde900)
                                .lineLimit(2).minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
                            Text(TransportReserve.subtitle(product: route.product.name, business: readableBusinessName(route.card.name), seats: groupSeats))
                                .buddyFont(13).foregroundStyle(Color.inkMuted)
                        } else {
                            ProductEyebrow(text: [route.card.name, route.card.category].compactMap { $0 }.joined(separator: " · "))
                            Text("Pedir reserva").buddyFont(26, .heavy).tracking(-0.6).foregroundStyle(Color.verde900)
                                .accessibilityAddTraits(.isHeader)
                        }
                    }
                }
                if let trip = route.trip {
                    serviceCard
                    if options.count > 1 && !OfferUnits.isTransport(route.card.category) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(OfferUnits.choiceTitle(category: route.card.category)).buddyFont(15, .heavy)
                                .foregroundStyle(Color.verde900).accessibilityAddTraits(.isHeader)
                            PriceOptionRows(options: options, selectedId: pres.id, isService: true, fallbackPhoto: nil) { id in
                                presId = id
                                people = min(people, maxPeople)
                            }
                        }
                    }
                    tripRoute(trip)
                }
                if sharePres != nil { carChoice }
                VStack(alignment: .leading, spacing: 10) {
                    Text(transportMode ? "¿Qué día?" : "Fecha").buddyFont(transportMode ? 15 : 14, .heavy).foregroundStyle(Color.verde900)
                        .accessibilityAddTraits(.isHeader)
                    DayStrip(days: days, selection: $day)
                    Text("Se reserva con 1 día de anticipación.").buddyFont(12).foregroundStyle(Color.inkMuted)
                }
                if transportMode { transportTime } else {
                HStack {  // hora libre: aún no hay horarios por servicio
                    Text(route.trip != nil ? "Hora de recojo" : "Hora").buddyFont(14, .heavy).foregroundStyle(Color.verde900)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    DatePicker("Hora", selection: $time, displayedComponents: .hourAndMinute)
                        .labelsHidden().tint(Color.verde900)
                        .environment(\.locale, Locale(identifier: "es_PE_POSIX@hours=h23"))
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                }
                if let trip = route.trip { tripReturn(trip) }
                // Auto completo: no se pregunta cuántos van; el auto es para todos sus asientos (Keyla, 17 Dic 2026).
                if !takesWholeCar {
                Group {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(transportMode ? (isRoute && !takesWholeCar ? "Asientos" : "Personas") : qtyLabel).buddyFont(14, .heavy).foregroundStyle(Color.verde900)
                            if transportMode {
                                if groupSeats != nil { Text("Máximo \(carSeats) por auto").buddyFont(12).foregroundStyle(Color.inkMuted) }
                            } else if route.trip == nil {
                                Text("\(PlaceGuideDetailSheet.soles(unitPrice)) \(perPerson ? "por persona" : perTrip ? pres.label : "c/u")").buddyFont(12).foregroundStyle(Color.inkMuted)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 0) {
                            Button { ScreenTime.shared.stepperTap(); if people > 1 { people -= 1 } } label: {
                                Image(systemName: "minus").buddyFont(14, .bold).frame(width: 44, height: 44)
                            }
                            .accessibilityLabel(countsPeople ? "Menos personas" : "Menos cantidad")
                            Text("\(people)").buddyFont(16, .heavy).frame(minWidth: 24)
                            Button { ScreenTime.shared.stepperTap(); if people < maxPeople { people += 1 } } label: {
                                Image(systemName: "plus").buddyFont(14, .bold).frame(width: 44, height: 44)
                            }
                            .accessibilityLabel(countsPeople ? "Más personas" : "Más cantidad")
                        }
                        .foregroundStyle(Color.verde900)
                        .background(Color.lienzo, in: Capsule())
                        // Un solo elemento para VoiceOver: desliza arriba o abajo para cambiar.
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(qtyLabel)
                        .accessibilityValue("\(people)")
                        .accessibilityAdjustableAction { dir in
                            switch dir {
                            case .increment: if people < maxPeople { people += 1 }
                            case .decrement: if people > 1 { people -= 1 }
                            @unknown default: break
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                }
                }
                if route.trip != nil { driverNote }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
        }
        .tracksScreen(.reserve)
        .overlay(alignment: .top) {
            Color.lienzo.frame(height: windowTopInset()).offset(y: -windowTopInset()).allowsHitTesting(false)
        }
        .background(Color.lienzo.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary).buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                        if let breakdown { Text(breakdown).buddyFont(12).foregroundStyle(Color.inkMuted) }
                    }
                    Spacer()
                    Text(BuddyFormat.price(total)).buddyFont(route.trip != nil || transportMode ? 22 : 16, .heavy).foregroundStyle(Color.verde900)
                }
                Text(transportMode ? "Pagas directo al conductor." : "Aún no pagas nada. \(readableBusinessName(route.card.name)) confirma por chat y le pagas directamente.")
                    .buddyFont(12).foregroundStyle(Color.inkMuted).frame(maxWidth: .infinity, alignment: .leading)
                if ownService {
                    // El dueño ve la pantalla como un viajero, pero no se puede pedir a sí mismo.
                    Text("Es tu negocio: así lo ven los viajeros. No puedes enviarte una solicitud.")
                        .buddyFont(13).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                } else {
                    ProductBottomBarButton(title: "Enviar solicitud") { send() }
                        .disabled(route.trip != nil && pickup.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
            .background(
                UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24)
                    .fill(Color.white).shadow(color: .black.opacity(0.06), radius: 8, y: -4)
                    .ignoresSafeArea(edges: .bottom)
            )
        }.liftsAboveKeyboard() }
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .navigationDestination(item: $chatTarget) { t in BusinessChatView(target: t, pushed: true) }
        .navigationDestination(item: $detail) { r in ProductDetailView(route: r) }
        .fullScreenCover(isPresented: $pickingPickup) { pickupMap }
        .onAppear {
            if pickup.isEmpty { pickup = route.trip?.pickup ?? "" }
            // Auto completo por debajo de S/ 200, o si se abrió el precio del auto, viene elegido (Keyla, 17 Dic 2026).
            if sharePres != nil && !didPreselect {
                didPreselect = true
                wholeCar = OfferUnits.chargesOnce(route.pres.unit) || TransportReserve.prefersWholeCar(carPrice: carPrice)
            }
        }
    }

    // MARK: Transporte (tablero «Transporte · 1. Pedir reserva»)

    /// El servicio elegido: foto, nombre y precio. Se toca para ver el detalle.
    private var serviceCard: some View {
        let cover = pres.photos?.first?.url ?? pres.photoUrl ?? route.product.coverUrl
        return Button { detail = ProductDetailRoute(card: route.card, product: route.product, presId: pres.id) } label: {
            HStack(spacing: 12) {
                Color.paleSage.frame(width: 48, height: 48)
                    .overlay(CachedImage(urlString: cover) { img in img.resizable().scaledToFill() } placeholder: {
                        BuddyIcon(name: .eventos, size: 20)
                    })
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 1) {
                    Text(route.product.name).buddyFont(15, .bold).foregroundStyle(Color.verde900).lineLimit(1)
                    Text("\(PlaceGuideDetailSheet.soles(unitPrice)) \(TransportListView.unitText(pres.unit))")
                        .buddyFont(12).foregroundStyle(Color.inkMuted).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.pressable)
        .accessibilityHint("Ver el detalle del servicio")
    }

    private func tripRoute(_ trip: TransportTrip) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ruta").buddyFont(15, .heavy).foregroundStyle(Color.verde900).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Circle().strokeBorder(Color.verde900, lineWidth: 3).frame(width: 12, height: 12)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Te recoge en").buddyFont(12).foregroundStyle(Color.inkMuted)
                        Text(pickup).buddyFont(16, .bold).foregroundStyle(Color.verde900).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button { pickingPickup = true } label: {
                        HStack(spacing: 5) {
                            LocationPin(size: 13)
                            Text("Cambiar").buddyFont(13, .bold)
                        }
                        .foregroundStyle(Color.verde900)
                        .padding(.horizontal, 12).frame(height: 34)
                        .background(Color.lienzo, in: Capsule())
                    }
                    .buttonStyle(.pressable)
                    .accessibilityLabel("Cambiar dónde te recoge")
                }
                .padding(.vertical, 12)
                Divider()
                HStack(spacing: 12) {
                    Circle().fill(Color(hex: "C8642F")).frame(width: 12, height: 12)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Destino").buddyFont(12).foregroundStyle(Color.inkMuted)
                        Text(trip.destination).buddyFont(16, .bold).foregroundStyle(Color.verde900)
                    }
                    Spacer()
                }
                .padding(.vertical, 12)
            }
            .padding(.horizontal, 16).padding(.vertical, 2)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    /// El mismo mapa de «Compartir un lugar»: tocar un lugar o dejar el pin en un punto.
    private var pickupMap: some View {
        let here = LocationService.current?.userLocation.map { ($0.coordinate.latitude, $0.coordinate.longitude) }
        return ElegirLugarEnMapaView(
            initialCoords: here ?? (-10.7351432, -75.2676019),
            categories: [],
            isSubmitting: false,
            errorMessage: nil,
            onPickSpot: { spot in pickup = spot.name; pickingPickup = false },
            onPropose: { name, _, _, _ in pickup = name; pickingPickup = false },
            pickTitle: "Recogerme aquí",
            proposeTitle: "Recogerme aquí",
            newEyebrow: "PUNTO DE RECOJO",
            namePlaceholder: "¿Dónde te recoge? Ej. Hostal Villa",
            suggestMapPlaces: true,
            onSwipeBack: { pickingPickup = false }
        )
        .overlay(alignment: .topLeading) {
            CircleBackButton { pickingPickup = false }
                .background(Color.white, in: Circle())
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                .padding(.leading, 20).padding(.top, 8)
        }
    }

    @ViewBuilder private func tripReturn(_ trip: TransportTrip) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("¿Te recoge de vuelta?").buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                tripChoice("Solo ida", on: !roundTrip) { roundTrip = false }
                tripChoice("Ida y vuelta", on: roundTrip) { roundTrip = true }
            }
            if roundTrip {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Hora de regreso").buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                        Text("Te recoge en \(trip.destination)").buddyFont(12).foregroundStyle(Color.inkMuted)
                    }
                    Spacer()
                    DatePicker("Hora de regreso", selection: $returnTime, displayedComponents: .hourAndMinute)
                        .labelsHidden().tint(Color.verde900)
                        .environment(\.locale, Locale(identifier: "es_PE_POSIX@hours=h23"))
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
            }
            if trip.noSignal {
                NoSignalNote(text: "En \(trip.destination) no hay señal. Deja la hora de regreso acordada desde aquí.")
            }
        }
    }

    private func tripChoice(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptic.select(); action() } label: {
            Text(title).buddyFont(14, .bold)
                .foregroundStyle(on ? Color.white : Color.verde900)
                .frame(maxWidth: .infinity).frame(height: 44)
                .background(on ? Color.verde700 : Color.white, in: Capsule())
                .overlay { if !on { Capsule().stroke(Color(hex: "DAD8CF"), lineWidth: 1) } }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// «¿Cómo quieres ir?» (tablero 1b): por persona/asiento, completando con otros viajeros,
    /// o el auto completo, exclusivo (Keyla, 17 Dic 2026).
    private var carChoice: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("¿Cómo quieres ir?").buddyFont(15, .heavy).foregroundStyle(Color.verde900).accessibilityAddTraits(.isHeader)
            HStack(spacing: 4) {
                carSegment(isRoute ? "Por asiento" : "Por persona", "\(BuddyFormat.priceShort(sharePres?.price ?? 0)) c/u", on: !wholeCar) { wholeCar = false }
                carSegment("Auto completo", "\(BuddyFormat.priceShort(carPrice)) · exclusivo", on: wholeCar) { wholeCar = true }
            }
            .padding(4)
            .background(Color(hex: "ECEEEB"), in: RoundedRectangle(cornerRadius: 22))
            // Compartir no es seguro: si no se llena el auto, el negocio ofrece el auto completo (Keyla, 17 Dic 2026).
            if !wholeCar {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "questionmark.circle").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.inkMuted).padding(.top, 1)
                        .accessibilityHidden(true)
                    Text("\(readableBusinessName(route.card.name)) busca otros viajeros para completar el auto, pero no es seguro. Si no se completa, te ofrecerá el auto completo.")
                        .buddyFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity)
            }
        }
    }

    private func carSegment(_ title: String, _ detail: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptic.select(); withAnimation(.snappy(duration: 0.2)) { action() } } label: {
            VStack(spacing: 2) {
                Text(title).buddyFont(15, .heavy).foregroundStyle(on ? Color.verde900 : Color.inkMuted)
                Text(detail).buddyFont(12).foregroundStyle(on ? Color.verde900.opacity(0.8) : Color.inkMuted)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background { if on { RoundedRectangle(cornerRadius: 18).fill(Color.white).shadow(color: .black.opacity(0.06), radius: 4, y: 1) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// «¿A qué hora?»: Mañana, Tarde o Noche; el conductor confirma la hora.
    private var transportTime: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("¿A qué hora?").buddyFont(15, .heavy).foregroundStyle(Color.verde900).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("El conductor confirma").buddyFont(12).foregroundStyle(Color.inkMuted)
            }
            HStack(spacing: 8) {
                ForEach(TransportReserve.periods, id: \.time) { p in
                    tripChoice(p.label, on: timeChoice == p.time) { timeChoice = p.time; choseTime = true }
                }
            }
        }
        .onAppear { if !choseTime { timeChoice = TransportReserve.defaultPeriod(product: route.product.name) } }
    }

    private var driverNote: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Nota para el conductor").buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                Spacer()
                Text("Opcional").buddyFont(12).foregroundStyle(Color.inkMuted)
            }
            TextField("Ej.: llevamos 2 mochilas grandes.", text: $note, axis: .vertical)
                .lineLimit(2...5).buddyFont(14).foregroundStyle(Color.verde900)
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(minHeight: 64, alignment: .topLeading)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color(hex: "DAD8CF"), lineWidth: 1))
        }
    }

    /// Abre el chat del negocio con el servicio y envía un solo mensaje con la solicitud.
    private func send() {
        // Formato fijo «Clave: valor»: el negocio lo lee como texto y la app lo
        // muestra como tarjeta de reserva (tablero «Transporte · 2. Solicitud enviada»).
        var lines = [ReservaRequest.header, route.product.name]
        let pick = pickup.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trip = route.trip {
            lines.append("Ruta: \(pick) → \(trip.destination)")
        } else if transportMode, let r = TransportRoutes.route(route.product.name) {
            lines.append("Ruta: \(r.from) → \(r.to)")
            if !pick.isEmpty { lines.append("Recojo en: \(pick.replacingOccurrences(of: "\n", with: " "))") }
        }
        lines.append("Fecha: \(dayText)")
        lines.append("\(route.trip != nil ? "Recojo" : "Hora"): \(timeText)")
        if route.trip != nil { lines.append("Regreso: \(roundTrip ? returnText : "Solo ida")") }
        if sharePres != nil { lines.append("Viaje: \(wholeCar ? "Auto completo" : "Compartido")") }
        lines.append("\(qtyLabel): \(sentPeople)")
        lines.append("Total: \(BuddyFormat.price(total))")
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        if !n.isEmpty { lines.append("Nota: \(n)") }
        let msg = lines.joined(separator: "\n")
        let cover = pres.photos?.first?.url ?? pres.photoUrl ?? route.product.coverUrl
        chatTarget = BusinessChatTarget(
            spotId: route.card.id.lowercased(), title: route.card.name,
            card: BizCard(kind: "product", title: route.product.name, subtitle: pres.label,
                          price: pres.price.map(BuddyFormat.price), imageUrl: cover,
                          productId: route.product.id),
            photoUrl: route.card.coverUrl, category: route.card.category, draft: msg, autoSend: true,
            booking: BookingDraft(
                productId: route.product.id, serviceName: route.product.name, unit: pres.unit,
                date: BookingRules.isoDay(days[day]), time: timeChoice ?? BookingRules.isoTime(time),
                returnTime: route.trip != nil && roundTrip ? BookingRules.isoTime(returnTime) : nil,
                routeFrom: route.trip != nil ? pickup.trimmingCharacters(in: .whitespaces)
                    : (transportMode ? TransportRoutes.route(route.product.name)?.from : nil),
                routeTo: route.trip?.destination ?? (transportMode ? TransportRoutes.route(route.product.name)?.to : nil),
                people: sentPeople, total: total, note: n.isEmpty ? nil : n))
    }
}

/// Las filas para elegir un precio: en la página del producto y al pedir transporte.
struct PriceOptionRows: View {
    let options: [FincasProduct.Presentation]
    let selectedId: String?
    let isService: Bool
    let fallbackPhoto: String?
    let pick: (String) -> Void

    private func title(_ pr: FincasProduct.Presentation) -> String {
        if pr.label.isEmpty { return isService ? "Opción" : "Presentación" }
        guard isService else { return pr.label }
        let s = pr.label.hasPrefix("1 ") ? "por " + pr.label.dropFirst(2) : pr.label
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    var body: some View {
        ForEach(options) { pr in
            let on = pr.id == selectedId
            Button { Haptic.select(); pick(pr.id) } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Circle().stroke(on ? Color.verde900 : Color(hex: "B9B7AE"), lineWidth: 2).frame(width: 22, height: 22)
                        if on { Circle().fill(Color.verde900).frame(width: 12, height: 12) }
                    }
                    // Foto de cada presentación: distingue dos «250 g» (Keyla, 2 Dic 2026).
                    // En un servicio no: sería la misma foto en cada fila.
                    if !isService {
                        CachedImage(urlString: pr.photos?.first?.url ?? pr.photoUrl ?? fallbackPhoto) { img in
                            img.resizable().scaledToFill()
                        } placeholder: { Color.paleSage }
                        .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityHidden(true)
                    }
                    Text(title(pr)).buddyFont(15, .bold).foregroundStyle(Color.verde900)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let p = pr.price {
                        Text(BuddyFormat.price(p)).buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                    }
                }
                .padding(.horizontal, 16).frame(minHeight: 64)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(on ? Color.verde900 : Color.clear, lineWidth: 2))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}

/// Solo el botón grande verde de la barra de abajo.
struct ProductBottomBarButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).buddyFont(16, .bold).foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(minHeight: 52)
                .background(Color.verde700, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Nombre del negocio para leer en una frase: «MASHIN» → «Mashin» (Keyla, 2 Dic 2026).
/// Solo cambia nombres escritos todo en mayúsculas; los demás quedan igual.
func readableBusinessName(_ name: String) -> String {
    let letters = name.filter(\.isLetter)
    guard letters.count > 3, letters == letters.uppercased() else { return name }
    return name.capitalized(with: Locale(identifier: "es_PE"))
}

/// Un producto de Yo · Guardados: busca el producto y su negocio y abre el mismo detalle de Inicio.
struct SavedProductDetailLoader: View {
    let saved: SavedProduct
    /// Estados · «Pedir por chat»: abre el producto y su chat de pedido de una vez.
    var autoOrder: Bool = false
    @Environment(\.dismiss) private var dismiss
    @State private var route: ProductDetailRoute?
    @State private var failed = false

    var body: some View {
        Group {
            if let route { ProductDetailView(route: route, autoOrder: autoOrder) }
            else {
                VStack(spacing: 14) {
                    HStack { CircleBackButton { dismiss() }; Spacer() }
                    Spacer()
                    if failed {
                        Text("Este producto ya no está disponible.").buddyFont(15, .bold).foregroundStyle(Color.verde900)
                    } else {
                        ProgressView().tint(Color.verde900)
                    }
                    Spacer()
                }
                .padding(.horizontal, 20).padding(.top, 8)
                .background(Color.lienzo.ignoresSafeArea())
                .toolbar(.hidden, for: .navigationBar)
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard route == nil, let spot = saved.spotId?.lowercased() else { failed = true; return }
        var found: FincasProduct?
        var offset = 0
        for _ in 0..<5 {
            guard let page = try? await APIClient.shared.fetchSpotProducts(spotId: spot, offset: offset) else { break }
            found = page.items.first { $0.id == saved.productId }
            if found != nil || page.hasMore != true || page.items.isEmpty { break }
            offset += page.items.count
        }
        guard let product = found else { failed = true; return }
        let card = SpotsStore.shared.spots.first { $0.id.lowercased() == spot }
            ?? SavedStore.shared.places.first { $0.id.lowercased() == spot }
            ?? Self.minimalCard(id: spot, name: saved.businessName ?? "Negocio")
        guard let card else { failed = true; return }
        route = ProductDetailRoute(card: card, product: product, presId: nil)
    }

    /// Tarjeta mínima del negocio cuando no está en memoria (solo id y nombre).
    static func minimalCard(id: String, name: String) -> APIPlaceCard? {
        let json: [String: Any] = ["id": id, "name": name, "photoCount": 0, "isNew": false, "buddyCount": 0, "buddies": []]
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(APIPlaceCard.self, from: data)
    }
}

/// Alto de la zona de la hora y la isla (la pantalla ignora esa zona arriba).
@MainActor func windowTopInset() -> CGFloat {
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    return scene?.keyWindow?.safeAreaInsets.top ?? 54
}


// Diseños «Negocio · Ubicación» y «Negocio · Fotos» (Keyla, 2 Dic 2026).
// Piezas de siempre: CircleBackButton, BuddyMap + BuddyDropPin, HomePlaceCard,
// la cámara/galería de photoCapture y las fotos del dueño (OwnerPhotoStore).

/// Ubicación sin agregar: el mapa apagado y una tarjeta al centro.
struct BusinessLocationEmptyScreen: View {
    let businessName: String
    let onAdd: () -> Void
    let onNoPlace: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let villaRica = CLLocationCoordinate2D(latitude: -10.7351, longitude: -75.2676)
        ZStack {
            BuddyMap(camera: .constant(.region(MKCoordinateRegion(center: villaRica, latitudinalMeters: 1500, longitudinalMeters: 1500))),
                     pins: [], showsUserLocation: false, interactive: false)
                .allowsHitTesting(false).accessibilityHidden(true)
                .ignoresSafeArea()
            Color.lienzo.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 0) {
                BusinessMapHeader(eyebrow: businessName, title: "Ubicación") { dismiss() }
                Spacer()
                VStack(spacing: 14) {
                    LocationPin(size: 28)
                        .frame(width: 72, height: 72)
                        .background(Color.terracota600.opacity(0.14), in: Circle())
                    Text("Aún no estás en el mapa").buddyFont(20, .heavy).foregroundStyle(Color.verde900)
                        .multilineTextAlignment(.center)
                    Text("Marca la entrada de tu negocio para que los viajeros te encuentren y sepan cómo llegar.")
                        .buddyFont(14).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(action: onAdd) {
                        HStack(spacing: 8) {
                            Image(systemName: "plus").buddyFont(15, .bold)
                            Text("Agregar ubicación").buddyFont(16, .bold)
                        }
                        .foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 52)
                        .background(Color.verde900, in: Capsule())
                    }
                    .buttonStyle(.pressable)
                    Button(action: onNoPlace) {
                        Text("No tengo local físico").buddyFont(14, .semibold).foregroundStyle(Color.verde900)
                            .underline().frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }
                .padding(22)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 24))
                .shadow(color: .black.opacity(0.08), radius: 16, y: 6)
                .padding(.horizontal, 20)
                Spacer()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
    }
}

/// Encabezado blanco sobre el mapa: atrás, nombre del negocio y título.
struct BusinessMapHeader: View {
    let eyebrow: String
    let title: String
    let onBack: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            CircleBackButton(action: onBack)
            VStack(alignment: .leading, spacing: 2) {
                if !eyebrow.isEmpty {
                    Text(eyebrow.uppercased()).font(.system(size: 11, weight: .bold)).tracking(1.2)
                        .foregroundStyle(Color.terracota600).lineLimit(1)
                }
                Text(title).font(.system(size: 22, weight: .heavy)).tracking(-0.5)
                    .foregroundStyle(Color.verde900).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        .padding(.horizontal, 16).padding(.top, 8)
    }
}

/// Una ubicación con punto en el mapa: dirección, referencia, mover el punto.
struct BusinessLocationMapScreen: View {
    let businessId: String
    let locationId: String
    @ObservedObject private var store = AccountStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var address: String?
    @State private var moving = false
    @State private var editingRef = false
    @State private var refDraft = ""
    @State private var saving = false
    @State private var errorText: String?
    /// «Cómo llegar» se abre por estado, no con un NavigationLink con cierre: así un refresco
    /// de la pantalla (referencia cargada) no cancela ni repite el push (Keyla, 3 Dic 2026: «bucle»).
    @State private var howToGetSpot: String?

    private var biz: ProtoBusiness? { store.businesses.first { $0.id == businessId } }
    private var loc: BusinessLocation? { biz?.locations?.first { $0.id == locationId } }

    var body: some View {
        let l = loc
        let coord = CLLocationCoordinate2D(latitude: l?.lat ?? -10.7351, longitude: l?.lng ?? -75.2676)
        ZStack {
            BuddyMap(camera: .constant(.region(MKCoordinateRegion(center: coord, latitudinalMeters: 500, longitudinalMeters: 500))),
                     pins: [BuddyMapPin(id: "negocio", coordinate: coord, anchor: .bottom) { _ in
                         VStack(spacing: 6) {
                             Text(l?.name ?? biz?.name ?? "").buddyFont(12, .bold).foregroundStyle(Color.verde900)
                                 .lineLimit(1).padding(.horizontal, 10).padding(.vertical, 5)
                                 .background(Color.white, in: Capsule())
                                 .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                             BuddyDropPin(symbol: "storefront.fill")
                         }
                     }],
                     showsUserLocation: false, interactive: true)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                BusinessMapHeader(eyebrow: biz?.name ?? "", title: (biz?.locations?.count ?? 0) > 1 ? (l?.name ?? "Ubicación") : "Ubicación") { dismiss() }
                Spacer()
                infoCard(l)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .task(id: "\(l?.lat ?? 0),\(l?.lng ?? 0)") { await loadAddress(coord) }
        .task { await loadReference() }
        .navigationDestination(item: $howToGetSpot) { spot in
            BusinessHowToGetScreen(spotId: spot, farmId: businessId, businessName: loc?.name ?? biz?.name ?? "",
                                   coordinate: loc.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) })
        }
        .fullScreenCover(isPresented: $moving) {
            ElegirLugarEnMapaView(initialCoords: (coord.latitude, coord.longitude),
                                  categories: [], isSubmitting: saving, errorMessage: errorText,
                                  onPickSpot: { _ in },
                                  onPropose: { _, _, lat, lng in Task { await save(lat: lat, lng: lng, reference: nil); moving = errorText != nil } },
                                  pickTitle: "Guardar aquí", proposeTitle: "Guardar aquí", newEyebrow: "MOVER EL PUNTO",
                                  fixedName: l?.name ?? biz?.name ?? "",
                                  onSwipeBack: { moving = false })
            // Salida sin guardar, como el resto de pantallas (Keyla, 4 Dic 2026: no tenía atrás).
            .overlay(alignment: .topLeading) {
                CircleBackButton { moving = false }
                    .padding(.leading, Spacing.edge).padding(.top, 8)
            }
        }
        .alert("Referencia", isPresented: $editingRef) {
            TextField("Ej. Frente a la plaza, puerta verde", text: $refDraft)
            Button("Cancelar", role: .cancel) {}
            Button("Guardar") { Task { await save(lat: nil, lng: nil, reference: refDraft) } }
        } message: { Text("Ayuda a los viajeros a encontrar la entrada. Máximo 140 letras.") }
    }

    private func infoCard(_ l: BusinessLocation?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(address ?? l?.address ?? "Tu punto en el mapa").buddyFont(17, .bold).foregroundStyle(Color.verde900)
                    Text("Villa Rica, Oxapampa, Pasco").buddyFont(13).foregroundStyle(Color.inkMuted)
                }
                Spacer(minLength: 8)
                // En revisión aún no lo ven los viajeros (Keyla, 4 Dic 2026).
                let inReview = biz?.pending == true || businessId.hasPrefix("pending-")
                Text(inReview ? "En revisión" : "En el mapa").buddyFont(12, .bold)
                    .foregroundStyle(inReview ? Color.terracota600 : Color.verde900)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(inReview ? Color.terracota600.opacity(0.12) : Color.paleSage, in: Capsule())
            }
            if let r = l?.reference, !r.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "arrow.turn.up.right").buddyFont(13, .semibold).foregroundStyle(Color.terracota600)
                    Text(r).buddyFont(14).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let errorText { Text(errorText).font(BT.footnote).foregroundStyle(Color.errorRed) }
            HStack(spacing: 10) {
                Button { errorText = nil; moving = true } label: {
                    Text("Mover el punto").buddyFont(15, .bold).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 48).background(Color.verde900, in: Capsule())
                }
                .buttonStyle(.pressable)
                Button { refDraft = l?.reference ?? ""; editingRef = true } label: {
                    Text(saving ? "Guardando…" : "Editar referencia").buddyFont(15, .bold).foregroundStyle(Color.verde900)
                        .frame(maxWidth: .infinity).frame(height: 48)
                        .overlay(Capsule().strokeBorder(Color.verde900, lineWidth: 1.5))
                }
                .buttonStyle(.pressable)
                .disabled(saving)
            }
            // Ubicación → Cómo llegar (Keyla, 3 Dic 2026): para cualquier negocio.
            if let spot = l?.spotId {
                Button { howToGetSpot = spot } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").buddyFont(17).foregroundStyle(Color.verde900)
                            .frame(width: 40, height: 40).background(Color.paleSage, in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Cómo llegar").buddyFont(15, .bold).foregroundStyle(Color.verde900)
                            Text("Opcional · paso a paso desde un punto conocido").buddyFont(12).foregroundStyle(Color.inkMuted)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").buddyFont(13, .semibold).foregroundStyle(Color.inkMuted)
                    }
                    .padding(.top, 4)
                    // Toda la fila abre «Cómo llegar», también el espacio vacío (Keyla, 4 Dic 2026).
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .padding(.vertical, -8)
            }
        }
        .padding(18)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 24))
        .shadow(color: .black.opacity(0.08), radius: 16, y: -2)
        .padding(.horizontal, 12).padding(.bottom, 12)
    }

    private func loadAddress(_ c: CLLocationCoordinate2D) async {
        guard let p = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude)).first else { return }
        address = [p.thoroughfare, p.subThoroughfare].compactMap { $0 }.joined(separator: " ").nonEmpty ?? p.name
        // Guarda la dirección para que la lista de Ubicaciones la muestre (no «Punto en el mapa»).
        let text = [p.thoroughfare.map { t in p.subThoroughfare.map { "\(t) \($0)" } ?? t }, p.locality]
            .compactMap { $0 }.joined(separator: ", ")
        if !text.isEmpty, loc?.address != text { update { $0.address = text } }
    }

    /// La referencia guardada en el servidor gana a la del teléfono.
    private func loadReference() async {
        guard let spot = loc?.spotId, let info = try? await APIClient.shared.fetchSpotInfo(spotId: spot),
              let r = info.reference, r != loc?.reference else { return }
        update { $0.reference = r }
    }

    private func update(_ change: (inout BusinessLocation) -> Void) {
        guard var b = biz, var locs = b.locations, let i = locs.firstIndex(where: { $0.id == locationId }) else { return }
        change(&locs[i]); b.locations = locs
        store.update(b)
    }

    private func save(lat: Double?, lng: Double?, reference: String?) async {
        let ref = reference?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let ref, ref.count > 140 { errorText = "La referencia es muy larga (máximo 140 letras)."; return }
        saving = true; errorText = nil
        defer { saving = false }
        if let spot = loc?.spotId {
            do {
                try await APIClient.shared.saveSpotPlace(spotId: spot, farmId: businessId, lat: lat, lng: lng, reference: ref)
            } catch {
                errorText = "No se pudo guardar. Revisa tu conexión e inténtalo otra vez."
                return
            }
        }
        update { l in
            if let lat, let lng { l.lat = lat; l.lng = lng; l.address = nil }
            if let ref { l.reference = ref.isEmpty ? nil : ref }
        }
        Haptic.success()
    }
}

/// Fotos del negocio: portada (como te ven en Inicio) y la galería.
struct BusinessPhotosScreen: View {
    let businessId: String
    @ObservedObject private var store = AccountStore.shared
    @ObservedObject private var photos = OwnerPhotoStore.shared
    @ObservedObject private var pending = PendingOwnerPhotos.shared
    @Environment(\.dismiss) private var dismiss
    @State private var selectedLocationId: String?
    @State private var capture = false
    @State private var coverCapture = false
    @State private var pendingRemoval: OwnerPhoto?
    private let maxPhotos = 10

    private var biz: ProtoBusiness? { store.businesses.first { $0.id == businessId } }
    private var placed: [BusinessLocation] { (biz?.locations ?? []).filter { $0.spotId != nil } }
    private var current: BusinessLocation? {
        placed.first { $0.id == selectedLocationId } ?? placed.first(where: \.isMain) ?? placed.first
    }
    private var ctx: BusinessEditContext? {
        guard let l = current, let spot = l.spotId else { return nil }
        return BusinessEditContext(businessId: businessId, locationId: l.id, spotId: spot)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                BusinessScreenHeader(eyebrow: biz?.name ?? "", title: "Fotos")
                // La misma pantalla con o sin ubicación (Keyla, 2 Dic 2026): sin
                // ubicación las fotos esperan en el teléfono.
                if ctx != nil, placed.count > 1 { locationChips }
                coverSection
                gallerySection
                if let ctx, let e = photos.errorText, !e.isEmpty, photos.uploading.contains(ctx.spotId) == false {
                    Text(e).font(BT.footnote).foregroundStyle(Color.errorRed)
                }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
        }
        .background(Color.lienzo.ignoresSafeArea())
        // Sin «Tomar foto / Galería» abajo (Keyla, 2 Dic 2026): «Agregar» abre lo mismo.
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .task(id: ctx?.spotId) {
            guard let ctx else { return }
            await photos.load(ctx.spotId)
            await pending.flush(ctx)
        }
        .photoCapture(isPresented: $capture, maxCount: max(1, maxPhotos - (ctx.map { photos.photos($0.spotId).count } ?? pending.list(businessId).count))) { datas in
            guard let ctx else { pending.add(businessId, images: datas); return }
            Task { await photos.add(ctx, images: datas) }
        }
        .background(EmptyView().photoCapture(isPresented: $coverCapture) { datas in
            guard let d = datas.first else { return }
            guard let ctx else {
                pending.add(businessId, images: [d])
                if let new = pending.list(businessId).last { pending.makeCover(businessId, new) }
                return
            }
            Task {
                let before = Set(photos.photos(ctx.spotId).map(\.id))
                await photos.add(ctx, images: [d])
                if let new = photos.photos(ctx.spotId).last, !before.contains(new.id) { await photos.makeCover(ctx, new) }
            }
        })
        .alert("¿Eliminar esta foto?", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })) {
            Button("Cancelar", role: .cancel) {}
            Button("Eliminar", role: .destructive) {
                if let p = pendingRemoval, let ctx { Task { await photos.remove(ctx, p) } }
                pendingRemoval = nil
            }
        } message: { Text("Deja de verse en tu ficha.") }
    }

    private var locationChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(placed) { l in
                    let on = l.id == current?.id
                    Button { selectedLocationId = l.id } label: {
                        Text(l.noPlace == true ? "\(l.name) · Sin local" : (l.address ?? l.name)).buddyFont(13, .bold).lineLimit(1).foregroundStyle(on ? .white : Color.verde900)
                            .padding(.horizontal, 14).frame(height: 36)
                            .background(on ? Color.verde900 : Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }

    /// Una foto de la galería: subida (con ubicación) o guardada en el teléfono.
    private struct Tile: Identifiable { let id: String; let url: String; var remote: OwnerPhoto?; var local: URL? }

    private var tiles: [Tile] {
        if let ctx { return photos.photos(ctx.spotId).map { Tile(id: $0.id, url: $0.url, remote: $0) } }
        return pending.list(businessId).map { Tile(id: $0.lastPathComponent, url: $0.absoluteString, local: $0) }
    }

    private var coverSection: some View {
        let cover = tiles.first?.url
        let b = biz
        let category = (b?.isLinkedAccount == false && b?.category != "Cuenta negocio") ? b?.category : nil
        // El nombre de ESTA ubicación, no el del negocio (Keyla, 2 Dic 2026).
        let locName = ctx.flatMap { c in b?.locations?.first { $0.spotId == c.spotId }?.name }
        let uploading = ctx.map { photos.uploading.contains($0.spotId) } ?? false
        let card = APIPlaceCard(id: "preview", name: locName ?? b?.name ?? "", destinationId: nil, destinationName: nil,
                                lat: 0, lng: 0, distanceMeters: nil, coverUrl: cover, coverUrls: nil, coverPhotos: nil,
                                coverAuthorName: nil, coverAuthorAvatarUrl: nil, category: category,
                                photoCount: 0, isNew: false, buddyCount: 0, buddies: [])
        return VStack(alignment: .leading, spacing: 8) {
            Text("Foto de portada").buddyFont(18, .heavy).foregroundStyle(Color.verde900)
            Text("Es la que ven los viajeros en Inicio y en el mapa. La entrada o el local funcionan mejor.")
                .buddyFont(13).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .center, spacing: 16) {
                HomePlaceCard(card: card, large: false)
                    .id(cover ?? "sin-portada")   // redibuja al cambiar la portada
                    .allowsHitTesting(false)
                    .overlay { if uploading { ProgressView() } }
                VStack(alignment: .leading, spacing: 10) {
                    Text("Así te ven en Inicio").buddyFont(13, .semibold).foregroundStyle(Color.inkMuted)
                    if cover == nil {
                        // Sin foto el lugar no sale en Inicio (Keyla, 2 Dic 2026).
                        Text("Agrega una foto para aparecer en Inicio.")
                            .buddyFont(13, .semibold).foregroundStyle(Color.terracota600)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button { coverCapture = true } label: {
                        Text(cover == nil ? "Poner portada" : "Cambiar portada").buddyFont(14, .bold).foregroundStyle(Color.verde900)
                            .padding(.horizontal, 16).frame(height: 44)
                            .overlay(Capsule().strokeBorder(Color.verde900, lineWidth: 1.5))
                    }
                    .buttonStyle(.pressable)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 22))
        }
    }

    private var gallerySection: some View {
        let list = tiles
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Tus fotos").buddyFont(18, .heavy).foregroundStyle(Color.verde900)
                Spacer()
                Text("\(list.count) de \(maxPhotos)").buddyFont(12, .semibold).foregroundStyle(Color.inkMuted)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, p in
                    Color.clear.aspectRatio(1, contentMode: .fit)
                        .overlay { CachedImage(urlString: p.url) { img in img.resizable().scaledToFill() } }
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .topLeading) {
                            if i == 0 {
                                Text("PORTADA").font(.system(size: 9, weight: .heavy)).tracking(0.8).foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 3).background(Color.verde900, in: Capsule())
                                    .padding(6)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            Menu {
                                if i != 0 {
                                    Button { makeCover(p) } label: { Text("Poner de portada") }
                                }
                                Button(role: .destructive) { remove(p) } label: { Text("Eliminar foto") }
                            } label: {
                                Image(systemName: "ellipsis").buddyFont(13, .bold).foregroundStyle(Color.verde900)
                                    .frame(width: 28, height: 28).background(Color.white.opacity(0.92), in: Circle())
                                    .frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Opciones de la foto")
                        }
                }
                if list.count < maxPhotos {
                    Button { capture = true } label: {
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay {
                                VStack(spacing: 6) {
                                    Image(systemName: "plus").buddyFont(18, .bold)
                                    Text("Agregar").buddyFont(12, .bold).lineLimit(1)
                                }
                                .foregroundStyle(Color.verde900)
                            }
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                }
            }
            if list.count < 3 {
                let n = 3 - list.count
                Text("Agrega \(n) foto\(n == 1 ? "" : "s") más. Los lugares con 3 o más fotos reciben más visitas.")
                    .buddyFont(13, .semibold).foregroundStyle(Color.verde900)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 14))
            }
            // Solo con al menos una foto (Keyla, 2 Dic 2026).
            if !list.isEmpty {
                if ctx == nil {
                    Text(businessId.hasPrefix("pending-") ? "Guardadas en tu teléfono. Se publican cuando aprobemos tu negocio." : "Guardadas en tu teléfono. Se publican cuando guardes tu ubicación.")
                        .buddyFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                }
                Text("Usa ⋯ en una foto para ponerla de portada o eliminarla.")
                    .buddyFont(12).foregroundStyle(Color.inkMuted)
            }
        }
    }

    private func makeCover(_ p: Tile) {
        if let ctx, let r = p.remote { Task { await photos.makeCover(ctx, r) } }
        else if let u = p.local { pending.makeCover(businessId, u) }
    }

    private func remove(_ p: Tile) {
        if let r = p.remote { pendingRemoval = r }
        else if let u = p.local { pending.remove(businessId, u) }
    }
}

/// «Negocio · Ubicación (sin local físico)» (Keyla, 2 Dic 2026): sin punto en
/// el mapa, un círculo de la zona; aparece en listas y búsquedas de Villa Rica.
struct BusinessNoPlaceScreen: View {
    let businessId: String
    let onHasPlace: () -> Void
    @ObservedObject private var store = AccountStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var modes: Set<String> = []
    @State private var saving = false
    @State private var errorText: String?
    @State private var loaded = false
    /// Lo guardado; «Guardar» solo se activa si algo cambió (Keyla, 2 Dic 2026).
    @State private var savedModes: Set<String>?
    private var changed: Bool { existing == nil ? !modes.isEmpty : (!modes.isEmpty && modes != savedModes) }
    private static let options: [(id: String, label: String, icon: String)] = [
        ("delivery", "Delivery", "box.truck"), ("ferias", "Ferias", "tent"), ("domicilio", "A domicilio", "house")]

    private var biz: ProtoBusiness? { store.businesses.first { $0.id == businessId } }
    private var existing: BusinessLocation? { biz?.locations?.first { $0.noPlace == true } }
    /// Ciudades donde atiende, leídas del servidor (Keyla, 2 Dic 2026: antes decía siempre "Villa Rica").
    @ObservedObject private var coverage = CoverageStore.shared
    private var cities: [String] { existing?.spotId.map { coverage.list($0).compactMap(\.name).filter { !$0.isEmpty } } ?? [] }
    private var citiesText: String {
        let c = cities.isEmpty ? ["Villa Rica"] : cities
        return c.count == 1 ? c[0] : c.dropLast().joined(separator: ", ") + " y " + c.last!
    }

    var body: some View {
        let villaRica = CLLocationCoordinate2D(latitude: -10.7351, longitude: -75.2676)
        ZStack {
            BuddyMap(camera: .constant(.region(MKCoordinateRegion(center: villaRica, latitudinalMeters: 2500, longitudinalMeters: 2500))),
                     pins: [], showsUserLocation: false, interactive: false)
                .allowsHitTesting(false).accessibilityHidden(true).ignoresSafeArea()
            Color.lienzo.opacity(0.35).ignoresSafeArea()
            GeometryReader { g in
                ZStack {
                    Circle().fill(Color.terracota600.opacity(0.12))
                        .overlay(Circle().strokeBorder(Color.terracota600, style: StrokeStyle(lineWidth: 2, dash: [6, 5])))
                        .frame(width: 280, height: 280)
                    Text("Atiendes en \(citiesText)").buddyFont(13, .heavy).foregroundStyle(Color.verde900)
                        .padding(.horizontal, 12).frame(height: 30)
                        .background(Color.white, in: Capsule()).shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                }
                .position(x: g.size.width / 2, y: g.size.height * 0.36)
            }
            .accessibilityHidden(true)
            VStack(spacing: 0) {
                BusinessMapHeader(eyebrow: biz?.name ?? "", title: "Ubicación") { dismiss() }
                Spacer()
                card
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .onAppear {
            guard !loaded else { return }
            loaded = true
            modes = Set(existing?.reachModes ?? ["delivery"])
            if let e = existing { savedModes = Set(e.reachModes ?? []) }
        }
        .task { await loadModes() }
        .task { await loadCities() }
    }

    private func loadCities() async {
        guard let spot = existing?.spotId else { return }
        await coverage.load(spot)
    }

    @ViewBuilder private var chips: some View {
        ForEach(Self.options, id: \.id) { o in
            let on = modes.contains(o.id)
            Button {
                if on { modes.remove(o.id) } else { modes.insert(o.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: o.icon).buddyFont(13, .semibold)
                    Text(o.label).buddyFont(13, on ? .bold : .semibold).lineLimit(1).fixedSize()
                }
                .foregroundStyle(on ? Color.white : Color.verde900)
                .padding(.horizontal, 13).frame(height: 36)
                .background(on ? Color.verde900 : Color.white, in: Capsule())
                .overlay(Capsule().strokeBorder(on ? Color.clear : Color.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Sin local físico").buddyFont(17, .heavy).foregroundStyle(Color.verde900)
                    Text("Apareces en listas y búsquedas de \(citiesText), no como un punto en el mapa.")
                        .buddyFont(13).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Text("Solo listas").buddyFont(11, .bold).foregroundStyle(Color.terracota600)
                    .padding(.horizontal, 9).frame(height: 26).background(Color.terracota600.opacity(0.14), in: Capsule())
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("¿Cómo te encuentran los viajeros?").buddyFont(13, .heavy).foregroundStyle(Color.verde900)
                FlowLayout(spacing: 8) { chips }
            }
            if let errorText { Text(errorText).font(BT.footnote).foregroundStyle(Color.errorRed) }
            HStack(spacing: 8) {
                Button { onHasPlace() } label: {
                    Text("Ya tengo un local").buddyFont(14, .bold).foregroundStyle(Color.verde900)
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .overlay(Capsule().strokeBorder(Color.verde900, lineWidth: 1.5))
                }
                .buttonStyle(.pressable)
                Button { Task { await save() } } label: {
                    Text(saving ? "Guardando…" : "Guardar").buddyFont(14, .bold).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .background(changed && !saving ? Color.verde900 : Color.verde900.opacity(0.35), in: Capsule())
                }
                .buttonStyle(.pressable)
                .disabled(saving || !changed)
            }
        }
        .padding(18)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 24))
        .shadow(color: .black.opacity(0.12), radius: 16, y: 4)
        .padding(.horizontal, 16).padding(.bottom, 16)
    }

    private func save() async {
        saving = true; errorText = nil
        defer { saving = false }
        guard var b = biz else { return }
        var list = b.locations ?? []
        let sorted = Array(modes).sorted()
        if let i = list.firstIndex(where: { $0.noPlace == true }) {
            if let spot = list[i].spotId {
                do { try await APIClient.shared.saveSpotPlace(spotId: spot, farmId: businessId, reachModes: sorted) }
                catch { errorText = "No pudimos guardar. Revisa tu conexión e inténtalo otra vez."; return }
            }
            list[i].reachModes = sorted
        } else {
            do {
                // La zona de Villa Rica (misma resolución que Inicio).
                let r = try await APIClient.shared.resolveLocation(lat: -10.7351, lng: -75.2676)
                let spot = try await APIClient.shared.createAreaSpot(farmId: businessId, name: b.name,
                                                                     destinationIds: r.map { [$0.destinationId] } ?? [])
                var loc = BusinessLocation(name: spot.name, lat: spot.lat, lng: spot.lng, spotId: spot.id)
                loc.noPlace = true
                loc.isMain = list.isEmpty
                loc.reachModes = sorted
                // Si esto falla, el lugar ya existe: se guarda en el teléfono y se reintenta al volver a guardar.
                try? await APIClient.shared.saveSpotPlace(spotId: spot.id, farmId: businessId, reachModes: sorted)
                list.append(loc)
            } catch {
                errorText = "No pudimos guardar. Revisa tu conexión e inténtalo otra vez."
                return
            }
        }
        b.locations = list
        store.update(b)
        savedModes = modes
        Haptic.success()
        dismiss()
    }

    /// Lo del servidor gana a lo del teléfono.
    private func loadModes() async {
        guard let spot = existing?.spotId, let info = try? await APIClient.shared.fetchSpotInfo(spotId: spot),
              let server = info.reachModes, !server.isEmpty else { return }
        let set = Set(server)
        if modes == savedModes || savedModes == nil { modes = set }
        savedModes = set
        guard var b = biz, var locs = b.locations, let i = locs.firstIndex(where: { $0.noPlace == true }) else { return }
        locs[i].reachModes = server.sorted(); b.locations = locs
        store.update(b)
    }
}

// MARK: - Transporte (tablero «Ficha · ¿Necesitas transporte? → Transporte», 3 Dic 2026)
// Los servicios de los negocios de transporte de la zona, con la tarjeta de servicio de
// «Productos y servicios». Una acción por tarjeta: «Pedir reserva» (ServiceReserveView con la ruta).

/// Solicitud de reserva enviada como texto con formato fijo (el servidor solo
/// guarda tarjetas de producto o lugar). Se lee de vuelta para dibujar la tarjeta.
struct ReservaRequest: Equatable {
    static let header = "Solicitud de reserva"
    let title: String
    var route: String?
    var fields: [(label: String, value: String)] = []
    var total: String?
    var note: String?

    static func == (l: Self, r: Self) -> Bool { l.title == r.title && l.total == r.total && l.route == r.route }

    init?(body: String) {
        let lines = body.split(separator: "\n", omittingEmptySubsequences: true).map { String($0).trimmingCharacters(in: .whitespaces) }
        guard lines.count >= 3, lines[0] == Self.header else { return nil }
        title = lines[1]
        for l in lines.dropFirst(2) {
            guard let i = l.range(of: ": ") else { continue }
            let k = String(l[..<i.lowerBound]), v = String(l[i.upperBound...])
            switch k {
            case "Ruta": route = v
            case "Total": total = v
            case "Nota": note = v
            default: fields.append((k, v))
            }
        }
    }

    /// Solicitudes de antes de las reservas reales (17 Dic 2026): el texto solo dice «Dom 6».
    /// El día es el primero con ese número desde que se mandó (se pedía hasta 14 días antes).
    /// Vence al día siguiente; si no se entiende la fecha, no se marca.
    func isPast(sentAt: Date?, now: Date = Date()) -> Bool {
        guard let sentAt, let value = fields.first(where: { $0.label == "Fecha" })?.value,
              let day = value.split(whereSeparator: { !$0.isNumber }).first.flatMap({ Int($0) }) else { return false }
        for i in 0...31 {
            let iso = BookingRules.today(sentAt.addingTimeInterval(Double(i) * 86_400))
            if Int(iso.suffix(2)) == day { return iso < BookingRules.today(now) }
        }
        return false
    }
}

/// Aviso naranja: el lugar marcó «Sin señal de celular».
struct NoSignalNote: View {
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color(hex: "8A3F14"))
            Text(text).buddyFont(13, .semibold).foregroundStyle(Color(hex: "8A3F14"))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: "FBE7DA"), in: RoundedRectangle(cornerRadius: 16))
    }
}

struct TransportOffer: Identifiable, Hashable {
    let card: APIPlaceCard
    let product: FincasProduct
    let pres: FincasProduct.Presentation
    var id: String { card.id + "|" + product.id + "|" + pres.id }
}

struct TransportListView: View {
    let placeName: String
    let businesses: [APIPlaceCard]
    let visit: APIClient.VisitInfo?
    @Environment(\.dismiss) private var dismiss
    @State private var offers: [TransportOffer] = []
    @State private var loading = true
    @State private var filter: String?
    @State private var detail: ProductDetailRoute?
    @State private var reserve: ServiceReserveRoute?

    private var noSignal: Bool { visit?.hasSignal == false }
    private var companies: [String] {
        var seen = Set<String>(); return offers.map { readableBusinessName($0.card.name) }.filter { seen.insert($0).inserted }
    }
    private var shown: [TransportOffer] {
        guard let filter else { return offers }
        return offers.filter { readableBusinessName($0.card.name) == filter }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if companies.count > 1 { chips }
                    if noSignal {
                        NoSignalNote(text: "En \(placeName) no hay señal de celular. Acuerda la hora de regreso antes de ir.")
                    }
                    if loading {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                    } else if offers.isEmpty {
                        empty
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                                  alignment: .leading, spacing: 20) {
                            ForEach(shown) { offerCard($0) }
                        }
                        Text("Pagas directamente al conductor.")
                            .buddyFont(12).foregroundStyle(Color.inkMuted)
                            .frame(maxWidth: .infinity).padding(.top, 4)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
            }
            .background(Color.hueso.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            // Deslizar desde el borde vuelve a la ficha, como en el negocio y el lugar (4 Dic 2026).
            .edgeSwipeBack { dismiss() }
            .navigationDestination(item: $detail) { r in ProductDetailView(route: r) }
            .navigationDestination(item: $reserve) { r in ServiceReserveView(route: r) }
        }
        .tracksScreen(.transport)
        .task { await load() }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            CircleBackButton { dismiss() }
            VStack(alignment: .leading, spacing: 0) {
                Text("PARA LLEGAR A \(placeName.uppercased())")
                    .font(.system(size: 11, weight: .bold)).tracking(1.1)
                    .foregroundStyle(Color.terracota600).lineLimit(1)
                Text("Transporte").font(.system(size: 28, weight: .bold)).foregroundStyle(Color.verde900)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer()
        }
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                FilterChip(title: "Todos", selected: filter == nil) { Haptic.select(); filter = nil }
                ForEach(companies, id: \.self) { c in
                    FilterChip(title: c, selected: filter == c) { Haptic.select(); filter = filter == c ? nil : c }
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden).padding(.horizontal, -20)
    }

    @ViewBuilder private var empty: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Aún no hay transporte en Buddy para este lugar").buddyFont(16, .heavy).foregroundStyle(Color.verde900)
            Text("Mientras tanto, estos son los pasos para llegar.").buddyFont(13).foregroundStyle(Color.inkMuted)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        if let v = visit, !v.steps.isEmpty {
            TouristHowToGet(visit: v, placeName: placeName, showsTitle: true)
        }
    }

    /// La tarjeta de servicio de «Productos y servicios» + negocio, precio con su unidad y «Pedir reserva».
    private func offerCard(_ o: TransportOffer) -> some View {
        let cover = o.pres.photos?.first?.url ?? o.pres.photoUrl ?? o.product.coverUrl
        return VStack(alignment: .leading, spacing: 8) {
            Button { detail = ProductDetailRoute(card: o.card, product: o.product, presId: o.pres.id) } label: {
                VStack(alignment: .leading, spacing: 8) {
                    Color.paleSage.aspectRatio(1, contentMode: .fit)
                        .overlay(CachedImage(urlString: cover) { img in img.resizable().scaledToFill() } placeholder: {
                            BuddyIcon(name: .eventos, size: 28)
                        }.allowsHitTesting(false))
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                        // El recorte no limita el toque: una foto alta tapaba el botón volver
                        // y abría el detalle en vez de cerrar (bucle, 4 Dic 2026).
                        .contentShape(RoundedRectangle(cornerRadius: 18))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(TransportCard.shortName(o.product.name)).buddyFont(14, .bold).foregroundStyle(Color.verde900).lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if readableBusinessName(o.card.name).lowercased() != o.product.name.lowercased() {
                            Text(readableBusinessName(o.card.name)).buddyFont(12).foregroundStyle(Color.inkMuted).lineLimit(1)
                        }
                        if let price = o.pres.price {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(PlaceGuideDetailSheet.soles(price)).buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                                Text(Self.unitText(o.pres.unit)).buddyFont(12).foregroundStyle(Color.inkMuted)
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }
            .buttonStyle(.plain)
            Button { reserve = ServiceReserveRoute(card: o.card, product: o.product, pres: o.pres,
                                                   trip: TransportTrip(destination: placeName, noSignal: noSignal)) } label: {
                Text("Pedir reserva").buddyFont(14, .bold).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(minHeight: 40)
                    .background(Color.verde700, in: Capsule())
            }
            .buttonStyle(.pressable)
        }
    }

    /// «por viaje» → «el viaje», «por grupo» → «el grupo»; lo demás igual («por persona»).
    static func unitText(_ unit: String?) -> String {
        switch unit ?? "" {
        case "por viaje": return "el viaje"
        case "por grupo": return "el grupo"
        default: return unit ?? ""
        }
    }

    /// Cada servicio una vez, con su precio más bajo, de cada negocio de transporte.
    private func load() async {
        var out: [TransportOffer] = []
        await withTaskGroup(of: [TransportOffer].self) { group in
            for b in businesses {
                group.addTask {
                    guard let page = try? await APIClient.shared.fetchSpotProducts(spotId: b.id.lowercased()) else { return [] }
                    // Igual que la ficha: todo lo de un negocio de servicios (transporte) cuenta como servicio.
                    let serviceBusiness = await HomeRowsView.isServiceCategory(b.category)
                    return page.items.flatMap { p in
                        OfferUnits.listed(p.presentations ?? [])
                            .filter { $0.price != nil && (serviceBusiness || OfferUnits.isService($0.unit ?? "")) }
                            .map { TransportOffer(card: b, product: p, pres: $0) }
                    }
                }
            }
            for await part in group { out += part }
        }
        offers = TransportReserve.forPlace(out, town: "Villa Rica")
            .sorted { ($0.card.name, $0.product.name) < ($1.card.name, $1.product.name) }
        loading = false
    }
}
