import SwiftUI
import PhotosUI
import AuthenticationServices
import CoreLocation
import MapKit

// MARK: – Mi negocio: completar el perfil (horario, contacto, fotos, videos)
// Keyla, 20 Nov 2026. Se guarda en este teléfono mientras se define dónde vive
// en el servidor (spot de Buddy o fincas).

struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let dest = BusinessMedia.folder().appendingPathComponent("video-\(UUID().uuidString).\(received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension)")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedMovie(url: dest)
        }
    }
}

enum BusinessMedia {
    static func folder() -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("business-media", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }
    static func url(_ file: String) -> URL { folder().appendingPathComponent(file) }
}

struct BusinessProfileEditor: View {
    let businessId: String
    let isLinked: Bool
    let hasProducts: Bool
    /// Falso mientras cargan los productos: el checklist espera (Keyla, 26 Nov 2026).
    var checklistReady: Bool = true
    var onShowProducts: () -> Void = {}
    /// Con sede: la pantalla muestra solo el horario y el contenido de esa sede.
    var locationId: String? = nil
    var startEditingHours: Bool = false
    /// Una fila del panel abierta en su propia pantalla (tablero «Negocio ·
    /// Panel de mi negocio», 2 Dic 2026). nil = el panel con todas las filas.
    var section: BusinessPanelSection? = nil
    @ObservedObject private var store = AccountStore.shared
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var videoItems: [PhotosPickerItem] = []
    @State private var contactText = ""
    @State private var aboutText = ""
    @FocusState private var aboutFocused: Bool
    @State private var busy = false
    @State private var errorText: String? = nil
    @State private var hoursExpanded = false
    @State private var hoursSectionExpanded = true
    @State private var generalExpanded = true
    @State private var contentExpanded = false
    @State private var locationsExpanded = true
    /// Tocó la alerta "Obligatorio": la sección se marca en rojo hasta agregar una ubicación (Keyla, 26 Nov 2026).
    @State private var flagLocations = false
    @State private var showLocationPicker = false
    @State private var showNoPlace = false
    @State private var hoursEditing = false
    @State private var draftHours: [DayHours] = []
    // Para el visitante (migración 043, Keyla, 1 Dic 2026): pago, etiquetas y quién atiende.
    @State private var visitorExpanded = false
    @State private var payments: Set<String> = []
    @State private var tags: [String] = []
    @State private var newTag = ""
    @State private var attendantName = ""
    @State private var attendantNote = ""
    @State private var savedDetails: VisitorDetails? = nil
    @State private var detailsSaving = false
    @State private var detailsError: String? = nil
    /// «Guardado.» tras guardar en la pantalla Para el visitante / Etiquetas.
    @State private var detailsSavedNote = false

    struct VisitorDetails: Equatable {
        var payments: Set<String>; var tags: [String]; var name: String; var note: String
    }
    private var currentDetails: VisitorDetails {
        VisitorDetails(payments: payments, tags: tags,
                       name: attendantName.trimmingCharacters(in: .whitespaces),
                       note: attendantNote.trimmingCharacters(in: .whitespaces))
    }

    private let maxPhotos = 10
    private let maxVideos = 3

    private var biz: ProtoBusiness? { store.businesses.first { $0.id == businessId } }
    private var loc: BusinessLocation? { biz?.locations?.first { $0.id == locationId } }
    private var savedHours: [DayHours]? { locationId == nil ? biz?.hours : loc?.hours }
    private var hours: [DayHours] { savedHours ?? DayHours.defaults() }
    private var photos: [String] { (locationId == nil ? biz?.photoFiles : loc?.photoFiles) ?? [] }
    private var videos: [String] { (locationId == nil ? biz?.videoFiles : loc?.videoFiles) ?? [] }

    /// Escribe en la sede abierta (o en el negocio, datos viejos).
    private func updateMedia(_ change: @escaping (inout [DayHours]?, inout [String]?, inout [String]?) -> Void) {
        update { b in
            if let locationId, let k = b.locations?.firstIndex(where: { $0.id == locationId }) {
                var l = b.locations![k]
                change(&l.hours, &l.photoFiles, &l.videoFiles)
                b.locations![k] = l
            } else {
                change(&b.hours, &b.photoFiles, &b.videoFiles)
            }
        }
    }

    /// Lo que se guardó antes por negocio pasa a la sede principal (una vez).
    private func migrateToMainLocation() {
        guard locationId == nil, let b = biz,
              b.hours != nil || !(b.photoFiles ?? []).isEmpty || !(b.videoFiles ?? []).isEmpty,
              let k = b.locations?.firstIndex(where: \.isMain) ?? (b.locations?.isEmpty == false ? 0 : nil) else { return }
        update { b in
            var l = b.locations![k]
            if l.hours == nil { l.hours = b.hours }
            l.photoFiles = (l.photoFiles ?? []) + (b.photoFiles ?? [])
            l.videoFiles = (l.videoFiles ?? []) + (b.videoFiles ?? [])
            b.locations![k] = l
            b.hours = nil; b.photoFiles = nil; b.videoFiles = nil
        }
    }

    private func update(_ change: (inout ProtoBusiness) -> Void) {
        guard var b = biz else { return }
        change(&b)
        store.update(b)
    }

    var body: some View {
        if locationId != nil { locationBody }
        else if let section { sectionBody(section) }
        else { businessBody }
    }

    // MARK: Horario de atención (tablero «Negocio · Editar horario», 2 Dic 2026)

    enum HoursPreset: String { case todos, lunesSabado, personalizado }
    @State private var hoursPreset: HoursPreset = .personalizado
    @State private var commonFrom = 8 * 60
    @State private var commonTo = 18 * 60
    @State private var hoursSavedNote = false
    /// «Cambios guardados.» tras guardar Información general (Keyla, 2 Dic 2026).
    @State private var generalSavedNote = false

    private var locationBody: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    BusinessScreenHeader(eyebrow: locations.count > 1 ? (loc?.name ?? biz?.name ?? "") : (biz?.name ?? ""),
                                         title: "Horario de atención")
                    VStack(alignment: .leading, spacing: 10) {
                        Text("¿Cuándo atiendes?").buddyFont(14, .bold).foregroundStyle(Color.verde900)
                        HStack(spacing: 8) {
                            presetChip("Todos los días", .todos)
                            presetChip("Lunes a sábado", .lunesSabado)
                            presetChip("Personalizado", .personalizado)
                        }
                    }
                    if hoursPreset != .personalizado {
                        HStack(spacing: 10) {
                            timeBox("Abre", commonFrom) { m in commonFrom = m; applyPreset() }
                            timeBox("Cierra", commonTo) { m in commonTo = m; applyPreset() }
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Por día").buddyFont(14, .bold).foregroundStyle(Color.verde900)
                            Spacer()
                            Text("Apaga los días que no abres").buddyFont(12).foregroundStyle(Color.inkMuted)
                        }
                        VStack(spacing: 0) {
                            ForEach($draftHours) { $d in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 12) {
                                        Text(DayHours.names[d.day]).buddyFont(15, .bold).foregroundStyle(Color.verde900)
                                            .frame(width: 92, alignment: .leading)
                                        Text(d.open ? "\(HoursSummary.time(d.from)) – \(HoursSummary.time(d.to))" : "Cerrado")
                                            .buddyFont(14).foregroundStyle(Color.inkMuted)
                                        Spacer(minLength: 0)
                                        Toggle("", isOn: Binding(get: { d.open }, set: { v in
                                            d.open = v
                                            if hoursPreset != .personalizado { hoursPreset = .personalizado }
                                        }))
                                        .labelsHidden().tint(Color(red: 0x2F/255, green: 0x7A/255, blue: 0x4F/255))
                                        .accessibilityLabel("\(DayHours.names[d.day]) abierto")
                                    }
                                    if hoursPreset == .personalizado && d.open {
                                        HStack(spacing: 8) {
                                            Text("De").font(BT.caption1).foregroundStyle(Color.inkMuted)
                                            timePicker(d.from) { m in d.from = m }
                                            Text("a").font(BT.caption1).foregroundStyle(Color.inkMuted)
                                            timePicker(d.to) { m in d.to = m }
                                            Spacer(minLength: 0)
                                        }
                                    }
                                }
                                .padding(.horizontal, 16).padding(.vertical, 12)
                                if d.day < 6 { Rectangle().fill(Color.lineaSuave).frame(height: 1) }
                            }
                        }
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
                    }
                    if let errorText { Text(errorText).font(BT.footnote).foregroundStyle(Color.errorRed) }
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 200)
            }
            VStack(spacing: 8) {
                // Sin horario guardado se muestra una sugerencia: decirlo, para que no
                // parezca guardado (Keyla, 2 Dic 2026).
                Text(hoursSavedNote ? "Horario guardado."
                     : savedHours == nil ? "Es una sugerencia: aún no tienes horario. Revísalo y toca «Guardar cambios»."
                     : "Los viajeros verán «Abierto» o «Cerrado» según este horario.")
                    .buddyFont(12).foregroundStyle(savedHours == nil && !hoursSavedNote ? Color.terracota600 : Color.inkMuted)
                    .multilineTextAlignment(.center)
                Button(action: saveHours) {
                    Text("Guardar cambios").buddyFont(16, .bold).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 52)
                        .background(Color.verde900, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 34)
            .background(Color.white.shadow(.drop(color: .black.opacity(0.06), radius: 8, y: -4)),
                        in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
        }
        .ignoresSafeArea(edges: .bottom)
        .background(Color.lienzo.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        // La barra de pestañas tapaba «Guardar horario».
        .hidesBuddyTabBar()
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .onAppear {
            guard draftHours.isEmpty else { return }
            draftHours = hours
            hoursPreset = Self.detectPreset(hours)
            if let first = hours.first(where: \.open) { commonFrom = first.from; commonTo = first.to }
        }
    }

    /// Qué preset describe estos días: mismo horario y los días que tocan.
    private static func detectPreset(_ h: [DayHours]) -> HoursPreset {
        guard let f = h.first(where: \.open) else { return .personalizado }
        let same = h.filter(\.open).allSatisfy { $0.from == f.from && $0.to == f.to }
        guard same else { return .personalizado }
        if h.allSatisfy(\.open) { return .todos }
        if h.filter(\.open).map(\.day) == Array(0...5) { return .lunesSabado }
        return .personalizado
    }

    private func applyPreset() {
        guard hoursPreset != .personalizado else { return }
        draftHours = (0..<7).map { DayHours(day: $0, open: hoursPreset == .todos || $0 < 6, from: commonFrom, to: commonTo) }
    }

    private func presetChip(_ title: String, _ p: HoursPreset) -> some View {
        let on = hoursPreset == p
        return Button {
            Haptic.select()
            hoursPreset = p
            applyPreset()
        } label: {
            Text(title).buddyFont(13, .semibold).lineLimit(1).fixedSize()
                .foregroundStyle(on ? Color.white : Color.verde900)
                .padding(.horizontal, 14).frame(height: 38)
                .background(on ? Color.verde900 : Color.white, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func timeBox(_ label: String, _ minutes: Int, _ set: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).buddyFont(12).foregroundStyle(Color.inkMuted)
            timePicker(minutes, set)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
    }

    private func saveHours() {
        if let bad = draftHours.first(where: { $0.open && $0.to <= $0.from }) {
            errorText = "\(DayHours.names[bad.day]): la hora de cierre debe ser después de la de apertura."
            return
        }
        errorText = nil
        let saved = draftHours
        updateMedia { h, _, _ in h = saved }
        if isLinked, let spotId = loc?.spotId {
            Task { await pushHours(spotId: spotId, hours: saved) }
        }
        Haptic.success()
        hoursSavedNote = true
    }

    /// Datos del panel: los mismos para el panel y para cada fila abierta.
    private func loaders<V: View>(_ v: V) -> some View {
        v
        .onAppear {
            contactText = biz?.contact ?? ""; aboutText = biz?.about ?? ""; migrateToMainLocation()
            if categoriesLoaded { Task { await reloadCategories() } }
        }
        // Los lugares reclamados se avisan al servidor: así el lugar muestra
        // los productos del negocio. Se repite sin daño (el servidor lo ignora
        // si ya es suyo).
        .task { await syncLocationsFromServer(); await syncProfileWithServer(); await loadDetails(); await loadCategoriesIfNeeded() }
        // Fotos elegidas antes de tener ubicación: se suben a la primera que se guarde.
        .task(id: locations.compactMap(\.spotId).first) {
            guard let loc = locations.first(where: \.isMain) ?? locations.first, let spot = loc.spotId, isLinked else { return }
            await PendingOwnerPhotos.shared.flush(BusinessEditContext(businessId: businessId, locationId: loc.id, spotId: spot))
        }
        .task(id: locations.compactMap(\.spotId).joined()) {
            await findOwnPlace()
            await syncClaims()
            await loadLocationCovers()
        }
        // Pantalla completa (sin hoja que sube): tapa la barra de pestañas,
        // así el botón de guardar del mapa queda visible.
        .fullScreenCover(isPresented: $showLocationPicker) {
            NavigationStack { BusinessLocationPicker(businessId: businessId) }
        }
        .confirmationDialog("¿Quitar esta ubicación?", isPresented: Binding(get: { locationToRemove != nil }, set: { if !$0 { locationToRemove = nil } }),
                            titleVisibility: .visible) {
            Button("Quitar", role: .destructive) {
                if let id = locationToRemove { removeLocation(id) }
                locationToRemove = nil
            }
        } message: { Text("También se borra su horario y deja de verse en Inicio.") }
        .onChange(of: photoItems) { _, items in Task { await importPhotos(items) } }
        .onChange(of: videoItems) { _, items in Task { await importVideos(items) } }
    }

    private var checklistItems: [ProfileChecklist.Item] {
        let spotIds = locations.compactMap(\.spotId)
        return ProfileChecklist.items(about: biz?.about, contact: biz?.contact, locations: locations,
                                      isLinked: isLinked, hasProducts: hasProducts,
                                      // Mientras cargan las fotos cuenta como listo (igual que la categoría):
                                      // así «TU FICHA» no salta de 4 a 5 al abrir (Keyla, 2 Dic 2026).
                                      hasPlacePhotos: !pendingPhotos.list(businessId).isEmpty || !photosLoaded || spotIds.contains { !ownerPhotos.photos($0).isEmpty || feedCovers[$0] != nil },
                                      hasCategory: !categoriesLoaded || savedMain != nil)
    }

    /// Panel (tablero «Negocio · Panel de mi negocio», 2 Dic 2026): la tarjeta
    /// «TU FICHA» con el siguiente paso y una fila por cada parte de la ficha.
    private var businessBody: some View {
        loaders(
        VStack(alignment: .leading, spacing: 20) {
            if checklistReady { fichaCard }
            VStack(spacing: 0) {
                panelRow(.ubicacion, PanelRowContent(icon: "mappin.and.ellipse", title: "Ubicación",
                         summary: locations.isEmpty ? "Agrega dónde está tu negocio"
                            : "\(locations.count) ubicaci\(locations.count == 1 ? "ón" : "ones")\(mainCity.map { " · \($0)" } ?? "")",
                         done: !locations.isEmpty, required: true))
                panelDivider
                // Fotos justo después de Ubicación (Keyla, 2 Dic 2026).
                panelRow(.fotos, PanelRowContent(icon: "camera", title: "Fotos",
                         summary: photosRowSummary, done: photosLoaded && placePhotoCount >= 3,
                         // Fotos también es obligatorio (Keyla, 2 Dic 2026); sin parpadeo mientras cargan.
                         required: locations.isEmpty || photosLoaded))
                panelDivider
                panelRow(.descripcion, PanelRowContent(icon: "text.alignleft", title: "Descripción y categoría",
                         summary: [savedMainName, biz?.about].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
                            .nonEmpty ?? "Cuenta qué ofreces",
                         done: !(biz?.about ?? "").isEmpty && (!categoriesLoaded || savedMainName != nil),
                         required: categoriesLoaded && savedMainName == nil))
                panelDivider
                hoursPanelRow
                if mainSpotId != nil {
                    panelDivider
                    // Entrada: precio al llegar (tablero «Negocio · Entrada», 3 Dic 2026).
                    panelRow(.entrada, PanelRowContent(icon: "ticket", title: "Entrada",
                             summary: entryRowSummary, done: panelEntry != nil, required: false))
                    panelDivider
                    // Lugar turístico (tableros «Negocio · Lugar turístico», 3 Dic 2026).
                    panelRow(.lugar, PanelRowContent(icon: "mountain.2", title: "Lugar turístico",
                             summary: panelTouristKind.map { "Activado · \($0)" } ?? "Desactivado",
                             done: panelTouristKind != nil, required: false))
                }
                if isLinked {
                    panelDivider
                    panelRow(.visitante, PanelRowContent(icon: "person", title: "Para el visitante",
                             summary: visitorRowSummary ?? "Formas de pago y quién atiende",
                             done: visitorRowSummary != nil, required: false))
                    panelDivider
                    panelRow(.etiquetas, PanelRowContent(icon: "tag", title: "Etiquetas",
                             summary: (savedDetails?.tags ?? []).isEmpty ? "Lo que te distingue" : (savedDetails?.tags ?? []).joined(separator: " · "),
                             done: !(savedDetails?.tags ?? []).isEmpty, required: false))
                }
            }
            .background(Color.white, in: RoundedRectangle(cornerRadius: 22))
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .task(id: mainSpotId) { await loadPanelEntry() }
            .onAppear { Task { await loadPanelEntry() } }
            privateContactCard
            if let errorText { Text(errorText).font(BT.footnote).foregroundStyle(Color.errorRed) }
            // Quitar el negocio de esta cuenta (Keyla, 4 Dic 2026). El negocio sigue en fincas.
            Button { confirmRemoveBusiness = true } label: {
                Text("Quitar negocio").buddyFont(15, .bold).foregroundStyle(Color.errorRed)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.plain)
            .disabled(removingBusiness)
            .padding(.top, 8)
            .confirmationDialog("¿Quitar «\(biz?.name ?? "este negocio")»?", isPresented: $confirmRemoveBusiness, titleVisibility: .visible) {
                Button("Quitar negocio", role: .destructive) { Task { await removeBusiness() } }
            } message: { Text("Deja de verse en tu cuenta y ya no podrás administrarlo desde Buddy.") }
        }
        )
    }

    @State private var confirmRemoveBusiness = false
    @State private var removingBusiness = false
    @Environment(\.dismiss) private var dismissPanel

    private func removeBusiness() async {
        removingBusiness = true; defer { removingBusiness = false }
        do {
            try await AccountStore.shared.removeBusiness(id: businessId)
            dismissPanel()
        } catch {
            errorText = "No pudimos quitar el negocio. Intenta de nuevo."
        }
    }

    @State private var panelEntry: EntryInfo? = nil
    @State private var panelTouristKind: String? = nil
    private var mainSpotId: String? { (locations.first(where: \.isMain) ?? locations.first)?.spotId }
    private var entryRowSummary: String {
        guard let e = panelEntry else { return "¿Cobras entrada? Indícalo aquí" }
        if !e.charges { return "Gratis" }
        return e.fromPrice.map { "Desde \(EntryInfo.money($0))" } ?? "Gratis"
    }
    private func loadPanelEntry() async {
        guard let id = mainSpotId, let info = try? await APIClient.shared.fetchSpotInfo(spotId: id) else { return }
        panelEntry = info.entry
        panelTouristKind = info.touristKind
    }

    private var panelDivider: some View { Rectangle().fill(Color.lineaSuave).frame(height: 1) }

    private var mainCity: String? {
        let main = locations.first(where: \.isMain) ?? locations.first
        return main?.spotId.flatMap { spotCities[$0] }
    }

    private var placePhotoCount: Int {
        // Suma las fotos guardadas en el teléfono (negocio en revisión, sin lugar aún).
        locations.compactMap(\.spotId).reduce(0) { $0 + ownerPhotos.photos($1).count } + pendingPhotos.list(businessId).count
    }

    /// Hasta que llegan las fotos de todas las ubicaciones no se marca «Pendiente»: al abrir
    /// la app salía «1 de 3 fotos · Pendiente» un momento (Keyla, 2 Dic 2026).
    private var photosLoaded: Bool {
        locations.compactMap(\.spotId).allSatisfy { ownerPhotos.isLoaded($0) }
    }

    private var photosRowSummary: String {
        if locations.isEmpty {
            let n = pendingPhotos.list(businessId).count
            return n == 0 ? "Agrega al menos 3 fotos" : "\(n) foto\(n == 1 ? "" : "s") lista\(n == 1 ? "" : "s") · se publican con tu ubicación"
        }
        if !photosLoaded { return "Cargando fotos…" }
        let n = placePhotoCount
        if n >= 3 { return "\(n) fotos" }
        return n == 0 ? "Agrega al menos 3 fotos" : "\(n) de 3 fotos · agrega \(3 - n) más"
    }

    private var visitorRowSummary: String? {
        guard let d = savedDetails else { return nil }
        var parts: [String] = []
        if !d.payments.isEmpty { parts.append(PaymentMethod.all.filter(d.payments.contains).map(PaymentMethod.label).joined(separator: ", ")) }
        if !d.name.isEmpty { parts.append("Atiende \(d.name)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Horario: es de cada ubicación. Con una sola, la fila abre su horario.
    @ViewBuilder private var hoursPanelRow: some View {
        let done = !locations.isEmpty && locations.allSatisfy { $0.hours != nil }
        let label = panelRowLabel(PanelRowContent(icon: "clock", title: "Horario", summary: hoursSectionSummary, done: done,
                                                  required: false, pending: false))
        if locations.count == 1, let l = locations.first {
            NavigationLink(value: BusinessLocationRoute(businessId: businessId, locationId: l.id, editHours: l.hours == nil)) { label }
                .buttonStyle(.plain)
        } else {
            NavigationLink(value: BusinessSectionRoute(businessId: businessId, section: .horario)) { label }
                .buttonStyle(.plain)
        }
    }

    /// Lo que muestra una fila del panel (antes eran 6–7 parámetros sueltos).
    private struct PanelRowContent {
        let icon: String
        let title: String
        let summary: String
        let done: Bool
        let required: Bool
        var pending: Bool = false
    }

    private func panelRow(_ section: BusinessPanelSection, _ row: PanelRowContent) -> some View {
        NavigationLink(value: BusinessSectionRoute(businessId: businessId, section: section)) {
            panelRowLabel(row)
        }
        .buttonStyle(.plain)
    }

    private func panelRowLabel(_ row: PanelRowContent) -> some View {
        let (icon, title, summary, done, required, pending) = (row.icon, row.title, row.summary, row.done, row.required, row.pending)
        let warm = pending || (required && !done)
        let tint = warm ? Color(red: 0x8F/255, green: 0x43/255, blue: 0x18/255) : Color.verde900
        return HStack(spacing: 12) {
            panelIcon(icon, tint: tint)
                .frame(width: 40, height: 40)
                .background(warm ? Color(red: 0xF6/255, green: 0xDD/255, blue: 0xCB/255) : Color.paleSage,
                            in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).buddyFont(15, .bold).foregroundStyle(Color.verde900)
                Text(summary).font(.system(size: 13, weight: warm ? .semibold : .regular))
                    .foregroundStyle(warm ? Color(red: 0x8F/255, green: 0x43/255, blue: 0x18/255) : Color.inkMuted)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if done {
                Image(systemName: "checkmark.circle.fill").buddyFont(20)
                    .foregroundStyle(.white, Color(red: 0x2F/255, green: 0x7A/255, blue: 0x4F/255))
                    .accessibilityLabel("Completo")
            } else if warm {
                Text(required ? "Obligatorio" : "Pendiente").buddyFont(12, .bold).foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(Color.terracota600, in: Capsule())
            } else {
                Image(systemName: "chevron.right").buddyFont(13, .semibold).foregroundStyle(Color.inkMuted)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(warm ? Color(red: 0xFB/255, green: 0xF3/255, blue: 0xEC/255) : Color.clear)
        .contentShape(Rectangle())
    }

    /// Íconos de la app (BuddyIcon; la ubicación, el pin de Inicio). SF solo
    /// donde Buddy aún no tiene ícono (descripción, etiquetas).
    @ViewBuilder private func panelIcon(_ icon: String, tint: Color) -> some View {
        switch icon {
        case "mappin.and.ellipse": LocationPin(size: 20)
        case "clock": BuddyIcon(name: .horario, size: 22, color: tint)
        case "person": BuddyIcon(name: .yo, size: 22, color: tint)
        case "camera": BuddyIcon(name: .fotos, size: 22, color: tint)
        default: Image(systemName: icon).buddyFont(17, .medium).foregroundStyle(tint)
        }
    }

    /// «TU FICHA n de m listos» con el siguiente paso (ProfileChecklist de siempre).
    @ViewBuilder private var fichaCard: some View {
        let items = checklistItems
        let done = items.filter(\.done).count
        if let next = ProfileChecklist.next(items) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("TU FICHA").buddyFont(11, .bold).tracking(1.2)
                        .foregroundStyle(Color(red: 0xE8/255, green: 0x89/255, blue: 0x4E/255))
                    Spacer()
                    Text("\(done) de \(items.count) listos").buddyFont(13, .bold).foregroundStyle(.white)
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18))
                        Capsule().fill(Color(red: 0xE8/255, green: 0x89/255, blue: 0x4E/255))
                            .frame(width: g.size.width * CGFloat(done) / CGFloat(max(items.count, 1)))
                    }
                }
                .frame(height: 8)
                .accessibilityElement().accessibilityLabel("Ficha completa: \(done) de \(items.count)")
                Text(items.count - done == 1 ? "Falta un paso: \(Self.sentenceCase(next.label))" : "Siguiente: \(Self.sentenceCase(next.label))")
                    .buddyFont(16, .bold).foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                Text(fichaHint(next)).buddyFont(13).foregroundStyle(Color(red: 0xD5/255, green: 0xDD/255, blue: 0xD8/255))
                    .fixedSize(horizontal: false, vertical: true)
                fichaButton(next)
            }
            .padding(18)
            .background(Color.verde900, in: RoundedRectangle(cornerRadius: 24))
        }
    }

    private func fichaHint(_ next: ProfileChecklist.Item) -> String {
        switch next.label {
        case "Agrega tu ubicación": return "Sin ubicación, tu negocio no aparece en Inicio."
        case "Elige tu categoría": return "Sin categoría, tu negocio no aparece en Inicio."
        case "Sube fotos de tus ubicaciones": return "Los lugares con al menos 3 fotos reciben más visitas y mensajes."
        case "Añade tus productos": return "Los viajeros pueden preguntarte por cada producto."
        default: return "Una ficha completa ayuda a que los viajeros te elijan."
        }
    }

    @ViewBuilder private func fichaButton(_ next: ProfileChecklist.Item) -> some View {
        let title: String = {
            switch next.label {
            case "Sube fotos de tus ubicaciones": return "Agregar fotos"
            case "Agrega tu ubicación": return "Agregar ubicación"
            case "Añade tus productos": return "Agregar productos"
            default: return "Completar"
            }
        }()
        let label = Text(title).buddyFont(14, .bold).foregroundStyle(Color.verde900)
            .padding(.horizontal, 16).frame(height: 40).background(Color.white, in: Capsule())
        if next.target == "products" {
            Button { onShowProducts() } label: { label }.buttonStyle(.plain)
        } else if next.label.contains("horario"), let l = locations.first(where: { $0.hours == nil }) {
            NavigationLink(value: BusinessLocationRoute(businessId: businessId, locationId: l.id, editHours: true)) { label }.buttonStyle(.plain)
        } else {
            NavigationLink(value: BusinessSectionRoute(businessId: businessId, section: {
                switch next.label {
                case "Agrega tu ubicación": return .ubicacion
                case "Agrega tu WhatsApp": return .contacto
                case "Sube fotos de tus ubicaciones": return .fotos
                default: return .descripcion
                }
            }())) { label }.buttonStyle(.plain)
        }
    }

    /// WhatsApp privado: solo para avisos, el viajero no lo ve.
    private var privateContactCard: some View {
        let c = (biz?.contact ?? "").filter(\.isNumber)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock").buddyFont(17).foregroundStyle(Color.verde900).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(c.isEmpty ? "WhatsApp privado · sin agregar" : "WhatsApp privado · ••• ••• \(c.suffix(3))")
                    .buddyFont(14, .bold).foregroundStyle(Color.verde900)
                Text("Solo lo usamos para avisarte de mensajes nuevos. Los viajeros no lo ven.")
                    .buddyFont(12).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            NavigationLink(value: BusinessSectionRoute(businessId: businessId, section: .contacto)) {
                Text(c.isEmpty ? "Agregar" : "Cambiar").buddyFont(13, .bold).foregroundStyle(Color.verde900)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
    }

    /// Una fila abierta en su propia pantalla, con los mismos campos de siempre.
    @ViewBuilder
    private func sectionBody(_ section: BusinessPanelSection) -> some View {
        if section == .descripcion { editBusinessBody }
        // Sin barra de pestañas encima de «Guardar cambios» (como Horario).
        else if section == .visitante || section == .etiquetas { sectionBodyRows(section).hidesBuddyTabBar() }
        else if section == .fotos { loaders(BusinessPhotosScreen(businessId: businessId)) }
        else if section == .entrada, let id = mainSpotId {
            loaders(BusinessEntryScreen(spotId: id, farmId: businessId, businessName: biz?.name ?? "") { panelEntry = $0 })
        }
        else if section == .lugar, let id = mainSpotId {
            loaders(BusinessTouristScreen(spotId: id, farmId: businessId, businessName: biz?.name ?? "",
                                          entry: panelEntry) { panelTouristKind = $0 })
        }
        else if section == .ubicacion {
            // Diseños «Negocio · Ubicación» (Keyla, 2 Dic 2026): sin ubicación, la
            // tarjeta vacía; con una o más, «Ubicaciones».
            if locations.isEmpty {
                // Directo a «¿Dónde está tu negocio?»: la tarjeta «Aún no estás en
                // el mapa» repetía las mismas opciones (Keyla, 4 Dic 2026).
                // BusinessLocationEmptyScreen sigue en el código.
                loaders(BusinessLocationPicker(businessId: businessId))
                    .hidesBuddyTabBar()
            } else {
                // Con una o más (con local o sin local): la lista, para poder agregar más (Keyla, 2 Dic 2026).
                // Pantalla interna: sin barra de pestañas (Keyla, 2 Dic 2026).
                loaders(locationsMapList).hidesBuddyTabBar()
            }
        }
        else { sectionBodyRows(section) }
    }

    private func sectionBodyRows(_ section: BusinessPanelSection) -> some View {
        loaders(
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                BusinessScreenHeader(eyebrow: biz?.name ?? "", title: section.title)
                VStack(alignment: .leading, spacing: 14) {
                    switch section {
                    case .ubicacion: locationsContent
                    case .descripcion:
                        // Categoría también en revisión: la misma sección para todos (Keyla, 4 Dec 2026).
                        categoryCard; Divider().overlay(Color.hairline)
                        aboutCard
                        generalSaveBar
                    case .contacto:
                        contactCard
                        Text("Solo lo usamos para avisarte de mensajes nuevos. Los viajeros no lo ven.")
                            .font(BT.caption1).foregroundStyle(Color.inkMuted)
                        generalSaveBar
                    case .visitante, .etiquetas: visitorDetailsContent
                    case .horario: hoursList
                    case .entrada, .lugar: EmptyView()
                    case .fotos: photosContent
                    }
                }
                .padding(16)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 22))
                if let errorText { Text(errorText).font(BT.footnote).foregroundStyle(Color.errorRed) }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 140)
        }
        .safeAreaInset(edge: .bottom) { VStack(spacing: 0) {
            if section == .visitante || section == .etiquetas { detailsSaveBar }
        }.liftsAboveKeyboard() }
        .background(Color.lienzo.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        )
    }

    /// Barra fija «Guardar cambios» de Para el visitante y Etiquetas, como Horario:
    /// activa solo si algo cambió; «Guardando…» y luego «Guardado.» (Keyla, 2 Dic 2026).
    private var detailsSaveBar: some View {
        let changed = savedDetails != nil && savedDetails != currentDetails
        return VStack(spacing: 8) {
            if detailsSavedNote && !changed {
                Text("Guardado.").buddyFont(12).foregroundStyle(Color.inkMuted)
            }
            Button { Task { await saveDetails() } } label: {
                Text(detailsSaving ? "Guardando…" : "Guardar cambios").buddyFont(16, .bold).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(changed && !detailsSaving ? Color.verde900 : Color.verde900.opacity(0.35), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!changed || detailsSaving)
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 12)
        .background(Color.white.shadow(.drop(color: .black.opacity(0.06), radius: 8, y: -4)),
                    in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
        .onChange(of: currentDetails) { _, _ in if savedDetails != currentDetails { detailsSavedNote = false } }
    }

    /// Varias ubicaciones: una fila por cada una, abre su horario.
    private var hoursList: some View {
        ForEach(Array(locations.enumerated()), id: \.element.id) { i, loc in
            if i > 0 { Divider().overlay(Color.hairline) }
            NavigationLink(value: BusinessLocationRoute(businessId: businessId, locationId: loc.id, editHours: loc.hours == nil)) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(loc.name).font(BT.footnoteBold).foregroundStyle(Color.ink)
                        // Sin horario no se muestra nada, como en la lista de ubicaciones (Keyla, 4 Dec 2026).
                        if let h = loc.hours {
                            Text(HoursSummary.text(h)).font(BT.footnote).foregroundStyle(Color.inkMuted)
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").buddyFont(12, .semibold).foregroundStyle(Color.inkMuted)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    /// Fotos del dueño por ubicación: las mismas piezas del panel del lugar.
    @ViewBuilder private var photosContent: some View {
        if locations.compactMap(\.spotId).isEmpty {
            Text("Primero agrega tu ubicación: las fotos se ven en su ficha.").font(BT.footnote).foregroundStyle(Color.inkMuted)
        }
        ForEach(locations.filter { $0.spotId != nil }, id: \.id) { loc in
            let ctx = BusinessEditContext(businessId: businessId, locationId: loc.id, spotId: loc.spotId!)
            if locations.count > 1 { Text(loc.name).font(BT.footnoteBold).foregroundStyle(Color.ink) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                BusinessAddPhotoTile(ctx: ctx)
                BusinessLocalPhotos(ctx: ctx, side: 100)
            }
            Text("Mantén presionada una foto para usarla de portada o quitarla. Al menos 3 fotos ayudan a que te visiten.")
                .font(BT.caption1).foregroundStyle(Color.inkMuted)
        }
    }

    // Qué falta, para completar el perfil.
    // Cada punto abre y muestra su sección (Keyla, 20 Nov 2026).
    private func go(_ target: String, _ proxy: ScrollViewProxy) {
        withAnimation(.easeInOut(duration: 0.25)) {
            switch target {
            case "general": generalExpanded = true
            case "hours": hoursExpanded = true
            case "content": contentExpanded = true
            case "locations":
                locationsExpanded = true
                if locations.isEmpty { flagLocations = true }
            default: break
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(target, anchor: .top) }
        }
    }

    /// Sin fila de puntos (Keyla, 20 Nov 2026: "muchos puntitos"): barra de
    /// progreso + UN solo paso siguiente que lleva a su sección.
    private var checklistComplete: Bool {
        let spotIds = locations.compactMap(\.spotId)
        return ProfileChecklist.next(ProfileChecklist.items(about: biz?.about, contact: biz?.contact, locations: locations,
                                           isLinked: isLinked, hasProducts: hasProducts,
                                           // Mientras cargan las fotos cuenta como listo (igual que la categoría):
                                      // así «TU FICHA» no salta de 4 a 5 al abrir (Keyla, 2 Dic 2026).
                                      hasPlacePhotos: !pendingPhotos.list(businessId).isEmpty || !photosLoaded || spotIds.contains { !ownerPhotos.photos($0).isEmpty || feedCovers[$0] != nil },
                                           hasCategory: !categoriesLoaded || savedMain != nil)) == nil
    }

    private func checklist(_ proxy: ScrollViewProxy) -> some View {
        let spotIds = locations.compactMap(\.spotId)
        let items = ProfileChecklist.items(about: biz?.about, contact: biz?.contact, locations: locations,
                                           isLinked: isLinked, hasProducts: hasProducts,
                                           // Mientras cargan las fotos cuenta como listo (igual que la categoría):
                                      // así «TU FICHA» no salta de 4 a 5 al abrir (Keyla, 2 Dic 2026).
                                      hasPlacePhotos: !pendingPhotos.list(businessId).isEmpty || !photosLoaded || spotIds.contains { !ownerPhotos.photos($0).isEmpty || feedCovers[$0] != nil },
                                           hasCategory: !categoriesLoaded || savedMain != nil)
        let done = items.filter(\.done).count
        let next = ProfileChecklist.next(items)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Completa tu perfil").font(.system(.title3).weight(.bold)).foregroundStyle(Color.brand)
                Spacer()
                Text("\(done) de \(items.count)").buddyFont(12, .semibold).foregroundStyle(Color.brand)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(Color.paleSage, in: Capsule())
            }
            ProgressView(value: Double(done), total: Double(items.count)).tint(Color.brand)
            if let next {
                // Sin ubicación: el "Siguiente" es la alerta obligatoria, en rojo (Keyla, 26 Nov 2026).
                let missingCategory = next.label == "Elige tu categoría"
                let required = (locations.isEmpty && next.target == "locations") || missingCategory
                let tint = required ? Color.errorRed : Color.brand
                let label = HStack(spacing: 8) {
                    if required {
                        Image(systemName: "exclamationmark.circle.fill").buddyFont(18).foregroundStyle(tint)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(required ? "Obligatorio:" : "Siguiente:").font(BT.footnote)
                                .foregroundStyle(required ? tint : Color.inkMuted)
                            Text(next.label).font(BT.footnoteBold).foregroundStyle(tint)
                        }
                        if required {
                            Text(missingCategory ? "Sin categoría, tu negocio no aparece en Inicio." : "Sin ubicación, tu negocio no aparece en Inicio.")
                                .font(BT.footnote).foregroundStyle(tint)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").buddyFont(12, .bold).foregroundStyle(tint)
                }
                .padding(.horizontal, 14).padding(.vertical, required ? 12 : 8).frame(minHeight: 44)
                .background(required ? Color.errorRed.opacity(0.10) : Color.sageTint,
                            in: RoundedRectangle(cornerRadius: required ? 16 : 22))
                // Horario: abre la primera sede sin horario, ya editándolo (Keyla, 26 Nov 2026).
                if next.label.contains("horario"), let sinHorario = locations.first(where: { $0.hours == nil }) {
                    NavigationLink(value: BusinessLocationRoute(businessId: businessId, locationId: sinHorario.id, editHours: true)) { label }
                        .buttonStyle(.plain)
                        .accessibilityHint("Abre el horario de \(sinHorario.name)")
                } else {
                    Button {
                        if next.target == "products" { onShowProducts() } else { go(next.target, proxy) }
                    } label: { label }
                    .buttonStyle(.plain)
                    .accessibilityHint("Ir a la sección")
                }
            } else {
                Text("Tu perfil está completo.").font(BT.footnote).foregroundStyle(Color.inkMuted)
            }
        }
    }

    private var hoursSectionSummary: String {
        if locations.isEmpty { return "Sin ubicaciones" }
        let sin = locations.filter { $0.hours == nil }.count
        if sin > 0 { return sin == locations.count ? "Falta el horario" : "Falta en \(sin) ubicación\(sin == 1 ? "" : "es")" }
        if locations.count == 1, let h = locations[0].hours { return HoursSummary.text(h) }
        return "Listo en \(locations.count) ubicaciones"
    }

    private var generalSummary: String {
        let hasAbout = !(biz?.about ?? "").isEmpty
        let hasContact = !(biz?.contact ?? "").isEmpty
        switch (hasAbout, hasContact) {
        case (true, true): return "Descripción y contacto listos"
        case (true, false): return "Falta el contacto"
        case (false, true): return "Falta la descripción"
        default: return "Agrega descripción y contacto"
        }
    }

    private var locations: [BusinessLocation] { biz?.locations ?? [] }

    private var locationsSummary: String {
        switch locations.count {
        case 0: return ""
        case 1: return locations[0].name
        default:
            let main = locations.first(where: \.isMain)?.name ?? locations[0].name
            return "\(locations.count) ubicaciones · Principal: \(main)"
        }
    }

    /// Cada sede se ve como la tarjeta de Inicio: lo que el visitante verá.
    /// Sin textos extra (Keyla, 21 Nov 2026: "no entiendo qué es Ubicaciones";
    /// la tarjeta conocida lo explica sola).
    /// Portada de cada sede con la regla del feed de Inicio: primera foto de la
    /// visita más reciente del lugar (Keyla, 21 Nov 2026: "como lo ve el visitante").
    @State private var feedCovers: [String: String] = [:]
    @ObservedObject private var ownerPhotos = OwnerPhotoStore.shared
    @ObservedObject private var pendingPhotos = PendingOwnerPhotos.shared
    /// Destino de cada lugar: sin él no se abre el mapa con su panel.
    @State private var spotDestinations: [String: String] = [:]
    /// spotId -> ciudad del lugar ("Villa Rica"), bajo el nombre en Ubicaciones (Keyla, 26 Nov 2026).
    @State private var spotCities: [String: String] = [:]

    private func loadLocationCovers() async {
        for loc in locations where loc.spotId != nil && spotDestinations[loc.spotId!] == nil {
            if let found = try? await APIClient.shared.searchCuratedSpots(query: loc.name),
               let hit = found.first(where: { $0.id == loc.spotId }) {
                if let d = hit.destinationId { spotDestinations[loc.spotId!] = d }
                if let c = hit.destination?.name { spotCities[loc.spotId!] = c }
            }
        }
        for spotId in locations.compactMap(\.spotId) { await ownerPhotos.load(spotId) }
        for spotId in locations.compactMap(\.spotId) where feedCovers[spotId] == nil {
            do {
                let g = try await APIClient.shared.fetchSpotGallery(spotId: spotId, limit: 1)
                if let first = g.visits.first?.coverPhoto { feedCovers[spotId] = first }
            } catch { dlog("🏪 [Covers] error \(error)") }
        }
    }

    /// Negocio sin sedes cuyo lugar ya está en Buddy con su mismo nombre: ese lugar
    /// es su ubicación (lo que ya ve el visitante). Solo se guarda en este teléfono.
    /// Ubicaciones desde el servidor (Keyla, 23 Nov 2026): cada teléfono guardaba
    /// su propia lista y mostraban lugares distintos. Ahora manda el servidor:
    /// se agregan los lugares del negocio que falten y se quitan los que ya no son
    /// suyos. Lo propio de cada sede (horario, fotos locales) se conserva.
    /// Perfil y horarios con el servidor (Keyla, 26 Nov 2026). Lo del servidor
    /// gana; lo que solo estaba en este teléfono se sube una vez.
    private func syncProfileWithServer() async {
        guard isLinked, let server = try? await APIClient.shared.fetchFarmProfile(farmId: businessId) else { return }
        let local = biz
        if server.about != nil || server.contact != nil {
            update { $0.about = server.about; $0.contact = server.contact ?? "" }
            aboutText = server.about ?? ""; contactText = server.contact ?? ""
        } else if (local?.about ?? "").isEmpty == false || (local?.contact ?? "").isEmpty == false {
            await pushProfile(about: local?.about, contact: local?.contact)
        }
        let serverHours = server.hours ?? [:]
        for l in locations {
            guard let spotId = l.spotId else { continue }
            if let h = serverHours[spotId] {
                update { b in
                    if let k = b.locations?.firstIndex(where: { $0.id == l.id }) { b.locations![k].hours = h }
                }
            } else if let h = l.hours {
                await pushHours(spotId: spotId, hours: h)
            }
        }
    }

    // MARK: Para el visitante

    private var visitorSummary: String {
        guard let d = savedDetails else { return "" }
        var parts: [String] = []
        if !d.payments.isEmpty { parts.append(PaymentMethod.all.filter(d.payments.contains).map(PaymentMethod.label).joined(separator: ", ")) }
        if !d.name.isEmpty { parts.append("Atiende \(d.name)") }
        return parts.isEmpty ? "Formas de pago, etiquetas y quién atiende" : parts.joined(separator: " · ")
    }

    @ViewBuilder private var visitorDetailsContent: some View {
        if section != .etiquetas {
        subsection("Formas de pago", icon: "creditcard") {
            TagFlow(spacing: 8) {
                ForEach(PaymentMethod.all, id: \.self) { m in
                    let on = payments.contains(m)
                    Button {
                        Haptic.select()
                        if on { payments.remove(m) } else { payments.insert(m) }
                    } label: {
                        // Elegida: verde lleno; sin elegir: blanca con borde (como los demás chips).
                        Text(PaymentMethod.label(m)).font(BT.footnoteBold)
                            .foregroundStyle(on ? Color.white : Color.verde900)
                            .padding(.horizontal, 14).frame(height: 36)
                            .background(on ? Color.verde900 : Color.white, in: Capsule())
                            .overlay(Capsule().stroke(on ? Color.clear : Color(hex: "DAD8CF"), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                }
            }
        }
        }
        if section == nil { Divider().overlay(Color.hairline) }
        if section != .visitante {
        subsection("Etiquetas", icon: "tag") {
            Text("Lo que te distingue, ej. «Café de la zona», «Miel». Hasta 6.")
                .font(BT.caption1).foregroundStyle(Color.inkMuted)
            if !tags.isEmpty {
                TagFlow(spacing: 8) {
                    ForEach(tags, id: \.self) { t in
                        Button { tags.removeAll { $0 == t } } label: {
                            HStack(spacing: 6) {
                                Text(t).font(BT.footnote)
                                Image(systemName: "xmark").buddyFont(10, .bold)
                            }
                            .foregroundStyle(Color.brand)
                            .padding(.horizontal, 12).frame(height: 32)
                            .background(Color.paleSage, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Quitar \(t)")
                    }
                }
            }
            if tags.count < 6 {
                HStack(spacing: 8) {
                    TextField("Nueva etiqueta", text: $newTag)
                        .font(BT.callout).padding(.horizontal, 14).frame(height: 44)
                        .background(Color.canvas, in: Capsule())
                        // Sin autocorrección: la palabra quedaba «pendiente» y el primer
                        // toque en Agregar solo la confirmaba (Keyla, 1 Dic 2026).
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(addTag)
                        .onChange(of: newTag) { _, t in if t.count > 24 { newTag = String(t.prefix(24)) } }
                    Button(action: addTag) {
                        Text("Agregar").font(BT.footnoteBold).foregroundStyle(Color.brand)
                            .padding(.horizontal, 14).frame(height: 44).background(Color.sageTint, in: Capsule())
                    }
                }
            }
        }
        }
        if section == nil { Divider().overlay(Color.hairline) }
        if section != .etiquetas {
        subsection("Quién te atiende", icon: "person") {
            TextField("Nombre, ej. Rosa", text: $attendantName)
                .font(BT.callout).padding(.horizontal, 14).frame(height: 44)
                .background(Color.canvas, in: Capsule())
                .onChange(of: attendantName) { _, t in if t.count > 40 { attendantName = String(t.prefix(40)) } }
            TextField("Una línea, ej. Dueña de la finca", text: $attendantNote)
                .font(BT.callout).padding(.horizontal, 14).frame(height: 44)
                .background(Color.canvas, in: Capsule())
                .onChange(of: attendantNote) { _, t in if t.count > 80 { attendantNote = String(t.prefix(80)) } }
            Text("Cuánto tardas en responder se calcula solo, con tus chats.")
                .font(BT.caption1).foregroundStyle(Color.inkMuted)
        }
        }
        if let detailsError { Text(detailsError).font(BT.footnote).foregroundStyle(Color.errorRed) }
        if section == nil, let saved = savedDetails, saved != currentDetails {
            HStack(spacing: 8) {
                Button { applyDetails(saved) } label: {
                    Text("Cancelar").font(BT.footnoteBold).foregroundStyle(Color.brand)
                        .frame(maxWidth: .infinity).frame(height: 44).background(Color.sageTint, in: Capsule())
                }
                Button { Task { await saveDetails() } } label: {
                    Text(detailsSaving ? "Guardando…" : "Guardar cambios").font(BT.footnoteBold).foregroundStyle(Color.inkInverse)
                        .frame(maxWidth: .infinity).frame(height: 44).background(Color.brand, in: Capsule())
                }
                .disabled(detailsSaving)
            }
            .padding(.top, 4)
        }
    }

    private func addTag() {
        let t = newTag.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "  ", with: " ")
        guard !t.isEmpty, tags.count < 6, !tags.contains(where: { $0.lowercased() == t.lowercased() }) else { newTag = ""; return }
        tags.append(t); newTag = ""
    }

    private func applyDetails(_ d: VisitorDetails) {
        payments = d.payments; tags = d.tags; attendantName = d.name; attendantNote = d.note; newTag = ""
    }

    private func loadDetails() async {
        guard isLinked, let p = try? await APIClient.shared.fetchFarmProfile(farmId: businessId) else { return }
        let d = VisitorDetails(payments: Set(p.paymentMethods ?? []), tags: p.tags ?? [],
                               name: p.attendantName ?? "", note: p.attendantNote ?? "")
        savedDetails = d; applyDetails(d)
    }

    private func saveDetails() async {
        let d = currentDetails
        detailsSaving = true; detailsError = nil
        defer { detailsSaving = false }
        do {
            try await APIClient.shared.saveFarmDetails(
                farmId: businessId, paymentMethods: PaymentMethod.all.filter(d.payments.contains), tags: d.tags,
                attendantName: d.name.isEmpty ? nil : d.name, attendantNote: d.note.isEmpty ? nil : d.note)
            savedDetails = d; applyDetails(d)
            detailsSavedNote = true
            Haptic.success()
            refreshInicioAfterOwnerChange("perfil")
        } catch {
            detailsError = "No pudimos guardar. Revisa tu conexión."
        }
    }

    private func pushProfile(about: String?, contact: String?) async {
        do { try await APIClient.shared.saveFarmProfile(farmId: businessId, about: about, contact: contact) }
        catch { errorText = "No pudimos publicar la descripción. Revisa tu conexión." }
    }

    private func pushHours(spotId: String, hours: [DayHours]) async {
        do {
            try await APIClient.shared.saveSpotHours(spotId: spotId, farmId: businessId, hours: hours)
            refreshInicioAfterOwnerChange("horario")
        } catch { errorText = "No pudimos publicar el horario. Revisa tu conexión." }
    }

    private func syncLocationsFromServer() async {
        guard isLinked, let server = try? await APIClient.shared.fetchFarmSpots(farmId: businessId) else { return }
        UserDefaults.standard.set(true, forKey: ownPlaceKey)
        let ids = Set(server.map(\.id))
        update { b in
            var list = (b.locations ?? []).filter { $0.spotId == nil || ids.contains($0.spotId!) }
            for s in server where !list.contains(where: { $0.spotId == s.id }) {
                var loc = BusinessLocation(name: s.name, lat: s.lat, lng: s.lng, spotId: s.id)
                loc.noPlace = s.noPlace == true ? true : nil
                list.append(loc)
            }
            if !list.isEmpty, !list.contains(where: \.isMain) { list[0].isMain = true }
            b.locations = list.isEmpty ? nil : list
        }
    }

    /// Solo una vez por negocio: si el dueño quita la ubicación, no vuelve sola.
    private var ownPlaceKey: String { "ownPlaceSearched.\(businessId)" }

    private func findOwnPlace() async {
        guard !UserDefaults.standard.bool(forKey: ownPlaceKey) else { return }
        guard locationId == nil, locations.isEmpty, let name = biz?.name, !name.isEmpty else { return }
        UserDefaults.standard.set(true, forKey: ownPlaceKey)
        guard
              let found = try? await APIClient.shared.searchCuratedSpots(query: name),
              let spot = found.first(where: { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }),
              let lat = spot.lat, let lng = spot.lng else { return }
        update { b in
            guard (b.locations ?? []).isEmpty else { return }
            b.locations = [BusinessLocation(name: spot.name, lat: lat, lng: lng, spotId: spot.id, isMain: true)]
        }
        dlog("🏪 [Locations] lugar propio encontrado: \(spot.name)")
    }

    /// Con lugar de Buddy: el mapa y su panel, como en Inicio. Sin él: la sede.
    private func placeRoute(_ loc: BusinessLocation) -> BusinessPlaceRoute? {
        guard let spotId = loc.spotId else { return nil }
        return BusinessPlaceRoute(businessId: businessId, locationId: loc.id, spotId: spotId,
                                  destinationId: spotDestinations[spotId], name: loc.name, lat: loc.lat, lng: loc.lng,
                                  noPlace: loc.noPlace == true)
    }

    private func locationCard(_ loc: BusinessLocation) -> some View {
        let c = placeCard(for: loc)
        // id con la portada: al llegar la foto la tarjeta se vuelve a pintar.
        return HomePlaceCard(card: c, large: false, city: loc.spotId.flatMap { spotCities[$0] })
            .id((c.coverUrl ?? loc.id) + (loc.spotId.flatMap { spotCities[$0] } ?? ""))
    }

    private func placeCard(for loc: BusinessLocation) -> APIPlaceCard {
        // Misma regla que Inicio: la foto del dueño primero, luego la última visita.
        let cover = loc.spotId.flatMap { ownerPhotos.cover($0) ?? feedCovers[$0] }
            ?? (loc.photoFiles ?? []).first.map { BusinessMedia.url($0).absoluteString }
        var card = APIPlaceCard(id: loc.id, name: loc.name, destinationId: nil, destinationName: nil,
                            lat: loc.lat, lng: loc.lng, distanceMeters: nil,
                            coverUrl: cover, coverUrls: nil, coverPhotos: nil,
                            coverAuthorName: nil, coverAuthorAvatarUrl: nil,
                            category: realCategory, photoCount: (loc.photoFiles ?? []).count,
                            isNew: false, buddyCount: 0, buddies: [])
        // Sin local: el mismo chip "A domicilio" que ve el visitante en Inicio.
        if loc.noPlace == true { card.delivers = true; card.noPlace = true }
        return card
    }

    private var ghostCard: APIPlaceCard {
        APIPlaceCard(id: "ghost", name: biz?.name ?? "", destinationId: nil, destinationName: nil,
                     lat: 0, lng: 0, distanceMeters: nil, coverUrl: nil, coverUrls: nil, coverPhotos: nil,
                     coverAuthorName: nil, coverAuthorAvatarUrl: nil, category: realCategory,
                     photoCount: 0, isNew: false, buddyCount: 0, buddies: [])
    }

    /// Solo una categoría real del catálogo; "Cuenta negocio" no lo es.
    private var realCategory: String? {
        guard let b = biz, !b.isLinkedAccount, b.category != "Cuenta negocio" else { return nil }
        return b.category
    }

    @ViewBuilder
    private var locationsContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            // La alerta de ubicación vive en "Siguiente"; al tocarla, la sección se marca en rojo (Keyla, 26 Nov 2026).
            if flagLocations && locations.isEmpty {
                Label("Agrega al menos una ubicación. Es obligatorio para aparecer en Inicio.",
                      systemImage: "exclamationmark.circle.fill")
                    .font(BT.footnoteBold).foregroundStyle(Color.errorRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(locations.sorted { $0.isMain && !$1.isMain }) { loc in
                        Group {
                            if loc.noPlace != true {
                                NavigationLink { BusinessLocationMapScreen(businessId: businessId, locationId: loc.id) } label: { locationCard(loc) }
                            } else if let r = placeRoute(loc) {
                                NavigationLink(value: r) { locationCard(loc) }
                            } else {
                                NavigationLink(value: BusinessLocationRoute(businessId: businessId, locationId: loc.id)) { locationCard(loc) }
                            }
                        }
                        .buttonStyle(.pressable)
                        .contextMenu {
                            if !loc.isMain {
                                Button { setMain(loc.id) } label: { Label("Hacer principal", systemImage: "star") }
                            }
                            Button(role: .destructive) { locationToRemove = loc.id } label: { Label("Quitar ubicación", systemImage: "trash") }
                        }
                        .accessibilityHint("Abre su horario y fotos. Mantén presionado para más opciones.")
                    }
                    if locations.isEmpty {
                        // Sin sedes: la tarjeta de Inicio de tu negocio, apagada, con un "+".
                        // Así se ve que aparecerás en Inicio, sin palabras extra.
                        Button { showLocationPicker = true } label: {
                            HomePlaceCard(card: ghostCard, large: false)
                                .opacity(0.5)
                                .overlay {
                                    Image(systemName: "plus")
                                        .buddyFont(22, .semibold).foregroundStyle(Color.white)
                                        .frame(width: 52, height: 52).background(Color.brand, in: Circle())
                                        .offset(y: -18)
                                }
                        }
                        .buttonStyle(.pressable)
                        .accessibilityLabel("Agregar ubicación")
                    }
                }
                .padding(.vertical, 4)
                // Centradas cuando caben (una sola sede queda al medio, Keyla 26 Nov 2026).
                .frame(minWidth: locationsRowWidth, alignment: .center)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { locationsRowWidth = $0 }
            // Otra sede: un botón con texto, no una tarjeta con "+" (se confundía
            // con agregar fotos, Keyla 26 Nov 2026).
            if !locations.isEmpty {
                Button { showLocationPicker = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus").buddyFont(14, .bold)
                        Text("Agregar otra ubicación").font(BT.footnoteBold)
                    }
                    .foregroundStyle(Color.brand)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .background(Color.sageTint, in: Capsule())
                }
                .buttonStyle(.pressable)
                .padding(.top, 4)
            }
            if let claimError {
                Text(claimError).font(BT.caption1).foregroundStyle(Color.errorRed)
            }
        }
    }

    /// Diseño «Negocio · Varias ubicaciones» (Keyla, 2 Dic 2026): el mapa con
    /// todos los puntos arriba y la lista de ubicaciones abajo.
    private var locationsMapList: some View {
        let sorted = locations.sorted { $0.isMain && !$1.isMain }
        let placed = sorted.filter { $0.noPlace != true }
        let lats = placed.map(\.lat), lngs = placed.map(\.lng)
        let midCenter = CLLocationCoordinate2D(latitude: lats.isEmpty ? -10.7351 : (lats.min()! + lats.max()!) / 2,
                                            longitude: lngs.isEmpty ? -75.2676 : (lngs.min()! + lngs.max()!) / 2)
        let span = max(800, ((lats.max() ?? 0) - (lats.min() ?? 0)) * 111_000 * 2.6,
                       ((lngs.max() ?? 0) - (lngs.min() ?? 0)) * 111_000 * 2.0)
        // Los pines quedan entre el encabezado y el panel, no debajo de ellos.
        let center = CLLocationCoordinate2D(latitude: midCenter.latitude + span / 111_000 * 0.12, longitude: midCenter.longitude)
        return ZStack(alignment: .top) {
            BuddyMap(camera: .constant(.region(MKCoordinateRegion(center: center, latitudinalMeters: span, longitudinalMeters: span))),
                     pins: placed.map { loc in
                         BuddyMapPin(id: loc.id, coordinate: CLLocationCoordinate2D(latitude: loc.lat, longitude: loc.lng),
                                     accessibilityLabel: loc.name, anchor: .bottom) { _ in
                             VStack(spacing: 6) {
                                 Text(loc.name).buddyFont(12, .bold).foregroundStyle(Color.verde900)
                                     .lineLimit(1).padding(.horizontal, 10).padding(.vertical, 5)
                                     .background(Color.white, in: Capsule())
                                     .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                                 BuddyDropPin(symbol: "storefront.fill")
                             }
                         }
                     },
                     showsUserLocation: false, interactive: true)
                .frame(height: 440).frame(maxWidth: .infinity)
                .ignoresSafeArea(edges: .top)
            // Sin local físico y sin puntos: el área donde atiendes, como en su pantalla.
            if placed.isEmpty && sorted.contains(where: { $0.noPlace == true }) {
                ZStack {
                    Circle().fill(Color.terracota600.opacity(0.12))
                        .overlay(Circle().strokeBorder(Color.terracota600, style: StrokeStyle(lineWidth: 2, dash: [6, 5])))
                        .frame(width: 220, height: 220)
                    Text("Atiendes en Villa Rica").buddyFont(13, .heavy).foregroundStyle(Color.verde900)
                        .padding(.horizontal, 12).frame(height: 30)
                        .background(Color.white, in: Capsule()).shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                }
                .padding(.top, 110)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            BusinessMapHeader(eyebrow: biz?.name ?? "", title: "Ubicaciones") { dismissScreen() }
            VStack(spacing: 0) {
                Spacer().frame(height: 360)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Capsule().fill(Color.border).frame(width: 40, height: 5).frame(maxWidth: .infinity)
                        HStack(alignment: .firstTextBaseline) {
                            Text("Tus ubicaciones").buddyFont(17, .heavy).foregroundStyle(Color.verde900)
                            Spacer()
                            Text("Cada una aparece en el mapa").buddyFont(12).foregroundStyle(Color.inkMuted)
                        }
                        ForEach(sorted) { loc in locationRow(loc) }
                        Button { showLocationPicker = true } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus").buddyFont(14, .bold)
                                Text("Agregar otra ubicación").buddyFont(14, .bold)
                            }
                            .foregroundStyle(Color.verde900)
                            .frame(maxWidth: .infinity).frame(height: 46)
                            .overlay(Capsule().strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                        }
                        .buttonStyle(.pressable)
                        if let claimError { Text(claimError).font(BT.caption1).foregroundStyle(Color.errorRed) }
                    }
                    .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 120)
                }
                .background(Color.lienzo, in: UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26))
                .shadow(color: .black.opacity(0.12), radius: 10, y: -4)
            }
        }
        .background(Color.lienzo.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(item: $editingLocation) { locationEditor($0) }
    }

    @ViewBuilder
    private func locationRow(_ loc: BusinessLocation) -> some View {
        let row = HStack(spacing: 12) {
            CachedImage(urlString: placeCard(for: loc).coverUrl) { img in img.resizable().scaledToFill() }
                placeholder: { Color.arena.overlay { Image(systemName: "storefront").foregroundStyle(Color.inkMuted) } }
                .frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(loc.name).buddyFont(15, .heavy).foregroundStyle(Color.verde900).lineLimit(1)
                    if loc.isMain {
                        Text("PRINCIPAL").buddyFont(10, .heavy).foregroundStyle(Color.brand)
                            .padding(.horizontal, 8).frame(height: 22).background(Color.paleSage, in: Capsule())
                    }
                }
                Text(loc.noPlace == true ? noPlaceSubtitle(loc) : (loc.address ?? "Punto en el mapa"))
                    .buddyFont(12).foregroundStyle(Color.inkMuted).lineLimit(1)
                    .task(id: loc.spotId) { await loadCities(loc) }
                // Sin horario no se muestra nada (Keyla, 4 Dec 2026).
                if let h = loc.hours {
                    Text(HoursSummary.text(h))
                        .buddyFont(12).foregroundStyle(Color.ink).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Menu {
                Button { editingLocation = loc } label: { Label("Editar", systemImage: "pencil") }
                if !loc.isMain { Button { setMain(loc.id) } label: { Label("Hacer principal", systemImage: "star") } }
                Button(role: .destructive) { locationToRemove = loc.id } label: { Label("Quitar ubicación", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis").buddyFont(15, .bold).foregroundStyle(Color.verde900)
                    .frame(width: 32, height: 32).background(Color.lienzo, in: Circle())
            }
            .accessibilityLabel("Opciones de \(loc.name)")
        }
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
        .contentShape(RoundedRectangle(cornerRadius: 18))
        Group {
            if loc.noPlace != true {
                NavigationLink { BusinessLocationMapScreen(businessId: businessId, locationId: loc.id) } label: { row }
            } else {
                // Sin local: abre su pantalla para cambiar cómo te encuentran.
                NavigationLink { BusinessNoPlaceScreen(businessId: businessId, onHasPlace: { showLocationPicker = true }) } label: { row }
            }
        }
        .buttonStyle(.pressable)
    }

    /// Ciudades donde atiende cada ubicación sin local, por spotId (Keyla, 2 Dic 2026).
    @ObservedObject private var coverage = CoverageStore.shared

    private func noPlaceSubtitle(_ loc: BusinessLocation) -> String {
        let c = loc.spotId.map { coverage.list($0).compactMap(\.name).filter { !$0.isEmpty } } ?? []
        guard !c.isEmpty else { return "Sin local físico" }
        return "Sin local físico · " + c.joined(separator: ", ")
    }

    private func loadCities(_ loc: BusinessLocation) async {
        guard loc.noPlace == true, let spot = loc.spotId else { return }
        await coverage.load(spot)
    }

    /// «Editar» del menu ⋯: abre la misma pantalla que tocar la fila.
    @State private var editingLocation: BusinessLocation?
    @ViewBuilder private func locationEditor(_ loc: BusinessLocation) -> some View {
        if loc.noPlace == true {
            BusinessNoPlaceScreen(businessId: businessId, onHasPlace: { editingLocation = nil; showLocationPicker = true })
        } else {
            BusinessLocationMapScreen(businessId: businessId, locationId: loc.id)
        }
    }

    @State private var claimError: String?
    /// Quitar una ubicación pide confirmación (Keyla, 2 Dic 2026).
    @State private var locationToRemove: String?
    @State private var locationsRowWidth: CGFloat = 0

    private func syncClaims() async {
        guard isLinked else { return }
        for loc in locations {
            guard let spotId = loc.spotId else { continue }
            do {
                try await APIClient.shared.claimFincasSpot(spotId: spotId, farmId: businessId)
            } catch {
                // Pedido cancelado (la pantalla se volvió a cargar): no es un rechazo.
                if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled { return }
                dlog("🏪 [Claim] \(spotId.prefix(8)) \(error)")
                await MainActor.run { claimError = "No pudimos confirmar \(loc.name) como tuyo. Si ya pertenece a otro negocio, escríbenos." }
            }
        }
    }

    private func setMain(_ id: String) {
        update { b in
            b.locations = b.locations?.map { var l = $0; l.isMain = (l.id == id); return l }
        }
        Haptic.success()
    }

    private func removeLocation(_ id: String) {
        UserDefaults.standard.set(true, forKey: ownPlaceKey)
        if isLinked, let spotId = locations.first(where: { $0.id == id })?.spotId {
            Task {
                do {
                    try await APIClient.shared.releaseFincasSpot(spotId: spotId, farmId: businessId)
                    refreshInicioAfterOwnerChange("ubicación")
                } catch {
                    dlog("🏪 [Locations] no se pudo soltar \(spotId): \(error)")
                }
            }
        }
        update { b in
            var list = b.locations ?? []
            let wasMain = list.first(where: { $0.id == id })?.isMain ?? false
            list.removeAll { $0.id == id }
            if wasMain, !list.isEmpty { list[0].isMain = true }
            b.locations = list.isEmpty ? nil : list
        }
    }

    private var contentSummary: String {
        let p = photos.count, v = videos.count
        if p == 0 && v == 0 { return "Sin fotos ni videos" }
        return "\(p) \(p == 1 ? "foto" : "fotos") · \(v) \(v == 1 ? "video" : "videos")"
    }

    /// Grupo plegable (Keyla, 20 Nov 2026): Información general, Contenido.
    private func group<Content: View>(_ title: String, icon: String, summary: String,
                                      expanded: Binding<Bool>, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.wrappedValue.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Group {
                        // El mismo pin de Inicio en toda la app (Keyla, 19 Nov 2026).
                        if icon == "app.pin" { LocationPin(size: 15) }
                        else { Image(systemName: icon).buddyFont(15, .semibold).foregroundStyle(Color.brand) }
                    }
                    .frame(width: 34, height: 34).background(Color.paleSage, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(BT.headline).foregroundStyle(Color.ink)
                        if !summary.isEmpty { Text(summary).font(BT.footnote).foregroundStyle(Color.inkMuted) }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down")
                        .buddyFont(13, .bold).foregroundStyle(Color.brand)
                        .rotationEffect(.degrees(expanded.wrappedValue ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded.wrappedValue ? "Ocultar" : "Mostrar")
            if expanded.wrappedValue { content() }
        }
        .padding(14)
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
        .cardShadow()
    }

    /// Parte dentro de un grupo: título pequeño, sin tarjeta propia.
    private func subsection<Content: View>(_ title: String, icon: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(BT.footnoteBold).foregroundStyle(Color.brand)
            content()
        }
    }

    private func card<Content: View>(_ title: String, icon: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: icon).buddyFont(15, .semibold).foregroundStyle(Color.brand)
                    .frame(width: 34, height: 34).background(Color.paleSage, in: RoundedRectangle(cornerRadius: 10))
                Text(title).font(BT.headline).foregroundStyle(Color.ink)
                Spacer()
            }
            content()
        }
        .padding(14)
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
        .cardShadow()
    }

    // MARK: Editar negocio (tablero «Negocio · Editar», 2 Dic 2026)
    // Se abre desde «Editar» en el encabezado y desde «Descripción y categoría».
    // Sin «Nombre del negocio» ni «Visible en Inicio»: el servidor aún no los guarda.
    @Environment(\.dismiss) private var dismissScreen
    @State private var bizSaving = false

    private var mainCoverCtx: BusinessEditContext? {
        guard let main = locations.first(where: \.isMain) ?? locations.first(where: { $0.spotId != nil }),
              let spot = main.spotId else { return nil }
        return BusinessEditContext(businessId: businessId, locationId: main.id, spotId: spot)
    }

    private var editBusinessBody: some View {
        loaders(
        VStack(spacing: 0) {
            // Encabezado fijo: el botón de volver no se va con el scroll (Keyla, 4 Dic 2026).
            HStack(spacing: 14) {
                CircleBackButton { dismissScreen() }
                VStack(alignment: .leading, spacing: 2) {
                    ProductEyebrow(text: biz?.name ?? "")
                    Text("Editar negocio").buddyFont(26, .heavy).tracking(-0.6)
                        .foregroundStyle(Color.verde900).accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Group {
                        VStack(alignment: .leading, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Categoría").buddyFont(14, .heavy).foregroundStyle(Color.verde900)
                                Text("Así te encuentran en los filtros de Inicio.").buddyFont(12).foregroundStyle(Color.inkMuted)
                            }
                            if catalog.isEmpty {
                                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12)
                            } else {
                                // Una sola categoría principal (Keyla, 26 Nov 2026).
                                FlowLayout(spacing: 8) {
                                    ForEach(catalog, id: \.id) { c in
                                        ProductChoiceChip(title: c.name, selected: mainCategory == c.id, height: 36) {
                                            mainCategory = c.id; extraCategories = []
                                        }
                                    }
                                }
                            }
                            if let categoryError { Text(categoryError).font(BT.caption1).foregroundStyle(Color.errorRed) }
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Descripción").buddyFont(14, .heavy).foregroundStyle(Color.verde900)
                        TextField("", text: $aboutText, axis: .vertical)
                            .lineLimit(4...)
                            .focused($aboutFocused)
                            .buddyFont(15).foregroundStyle(Color.verde900)
                            .padding(.horizontal, 16).padding(.vertical, 14)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(aboutFocused ? Color.verde900 : Color(hex: "DAD8CF"), lineWidth: aboutFocused ? 2 : 1))
                            .onChange(of: aboutText) { _, t in if t.count > maxAbout { aboutText = String(t.prefix(maxAbout)) } }
                        HStack {
                            Text("Cuenta qué ofreces y qué hace especial tu lugar.")
                            Spacer(minLength: 8)
                            Text("\(aboutText.count) / \(maxAbout)")
                                .foregroundStyle(aboutText.count >= maxAbout ? Color.errorRed : Color.inkMuted)
                        }
                        .buddyFont(12).foregroundStyle(Color.inkMuted)
                    }
                    if let errorText { Text(errorText).font(BT.footnote).foregroundStyle(Color.errorRed) }
                    if let e = ownerPhotos.errorText { Text(e).font(BT.footnote).foregroundStyle(Color.errorRed) }
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { VStack(spacing: 0) {
            ProductBottomBar(title: "Guardar cambios", enabled: generalChanged, busy: bizSaving) {
                Task { await saveBusinessEdit() }
            }
        }.liftsAboveKeyboard() }
        .background(Color.lienzo.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        )
    }

    /// Guarda lo que cambió: descripción (local y servidor) y categoría.
    private func saveBusinessEdit() async {
        let about = aboutText.trimmingCharacters(in: .whitespacesAndNewlines)
        let aboutChanged = about != (biz?.about ?? "")
        aboutFocused = false
        bizSaving = true
        defer { bizSaving = false }
        errorText = nil
        if aboutChanged {
            update { $0.about = about.isEmpty ? nil : about }
            if isLinked {
                let contact = (biz?.contact ?? "").trimmingCharacters(in: .whitespaces)
                await pushProfile(about: about.isEmpty ? nil : about, contact: contact.isEmpty ? nil : contact)
            }
            aboutText = about
        }
        await saveCategories()
        guard errorText == nil, categoryError == nil else { return }
        Haptic.success()
        dismissScreen()
    }

    private let maxAbout = 300

    // MARK: Categoría (Keyla, 22 Nov 2026): la misma cuadrícula de "Agrega tu
    // negocio"; una principal y hasta 2 adicionales, en todos los lugares.
    @State private var catalog: [APISpotCategory] = []
    @State private var mainCategory: String?
    @State private var extraCategories: [String] = []
    /// Lo guardado en el servidor: lo elegido solo cuenta al tocar "Guardar cambios"
    /// (una sola acción de guardar por sección, regla de diseño).
    @State private var savedMain: String?
    @State private var savedExtra: [String] = []
    @State private var categoriesLoaded = false
    @State private var categoryError: String?
    @State private var showAllCategories = false

    private var categoriesChanged: Bool { mainCategory != savedMain || extraCategories != savedExtra }

    private var categoryCard: some View {
        subsection("Categoría", icon: "square.grid.2x2") {
            if catalog.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12)
            } else {
                // Una sola categoría (Keyla, 26 Nov 2026): elegir la principal borra las extra.
                categoryCombo("Principal", selection: mainCategory, allowNone: false) { id in
                    mainCategory = id
                    extraCategories = []
                }
            }
            if let categoryError { Text(categoryError).font(BT.caption1).foregroundStyle(Color.errorRed) }
        }
        .task { await loadCategoriesIfNeeded() }
    }

    /// Al volver de «Editar negocio» se vuelve a leer: otra pantalla pudo cambiar la
    /// categoría y el checklist seguía pidiéndola (Keyla, 4 Dec 2026).
    private func reloadCategories() async {
        categoriesLoaded = false
        await loadCategoriesIfNeeded()
    }

    private func loadCategoriesIfNeeded() async {
        guard !categoriesLoaded else { return }
        if !isLinked {
            // En revisión: la lista de «Agrega tu negocio», guardada en el teléfono (Keyla, 4 Dec 2026).
            catalog = AddBusinessFlow.categories.map { APISpotCategory(id: $0, name: $0, icon: nil) }
            let c = biz?.category ?? ""
            savedMain = AddBusinessFlow.categories.contains(c) ? c : nil
            savedExtra = []
            mainCategory = savedMain; extraCategories = []
            categoriesLoaded = true
            return
        }
        async let c = try? await APIClient.shared.fetchSpotCategories()
        async let f = try? await APIClient.shared.fetchFarmCategories(farmId: businessId)
        let (cats, farm) = await (c, f)
        // Si la carga falla, no se marca como cargada: antes la ficha decía
        // «elige tu categoría · Obligatorio» aunque el negocio ya tenía una (Keyla, 2 Dic 2026).
        guard let farm else { dlog("🏪 [Categorías] no se pudo leer la categoría — reintento al volver"); return }
        categoriesLoaded = true
        catalog = cats ?? []
        savedMain = farm.main; savedExtra = farm.secondary
        mainCategory = savedMain; extraCategories = savedExtra
    }

    /// Nombre de la categoría guardada ("Fincas"), para el resumen del panel.
    private var savedMainName: String? {
        // En revisión la categoría vive en el teléfono: leerla siempre fresca.
        if !isLinked { return biz?.category.nonEmpty }
        return savedMain.flatMap { id in catalog.first { $0.id == id }?.name }
    }

    private func categoryCombo(_ label: String, selection: String?, allowNone: Bool, onPick: @escaping (String?) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(BT.caption1).foregroundStyle(Color.inkMuted)
            Menu {
                if allowNone { Button("Ninguna") { onPick(nil) } }
                ForEach(catalog.filter { !allowNone || $0.id != mainCategory }, id: \.id) { c in Button(c.name) { onPick(c.id) } }
            } label: {
                HStack(spacing: 4) {
                    Text(catalog.first { $0.id == selection }?.name ?? "Elegir")
                        .foregroundStyle(selection == nil ? Color.inkMuted : Color.ink)
                    Spacer()
                    Image(systemName: "chevron.down").buddyFont(11, .bold).foregroundStyle(Color.brand)
                }
                .font(BT.callout).padding(.horizontal, 12).frame(height: 44)
                .background(Color.canvas, in: Capsule())
            }
        }
    }

    private func saveCategories() async {
        guard categoriesChanged, let main = mainCategory else { return }
        if !isLinked {
            update { $0.category = main }
            savedMain = main; savedExtra = []
            categoryError = nil
            return
        }
        do {
            try await APIClient.shared.setFarmCategories(farmId: businessId, main: main, secondary: extraCategories)
            savedMain = main; savedExtra = extraCategories
            categoryError = nil
            showAllCategories = false
            refreshInicioAfterOwnerChange("categoría")
        } catch {
            categoryError = "No pudimos guardar la categoría. Intenta de nuevo."
        }
    }

    private var aboutCard: some View {
        return subsection("Descripción", icon: "text.alignleft") {
            ZStack(alignment: .topLeading) {
                // Crece con el texto: siempre se lee completo, sin cortarse (Keyla, 26 Nov 2026).
                TextField("Cuenta qué ofreces, qué te hace especial y qué puede vivir el visitante.",
                          text: $aboutText, axis: .vertical)
                    .lineLimit(4...)
                    .font(BT.callout).foregroundStyle(Color.ink)
                    .focused($aboutFocused)
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .onChange(of: aboutText) { _, t in
                        if t.count > maxAbout { aboutText = String(t.prefix(maxAbout)) }
                    }
            }
            .background(Color.canvas, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.errorRed, lineWidth: aboutText.count >= maxAbout ? 1.5 : 0))
            HStack {
                if aboutText.count >= maxAbout {
                    Text("Llegaste al máximo de \(maxAbout) caracteres.").font(BT.caption1).foregroundStyle(Color.errorRed)
                }
                Spacer()
                Text("\(aboutText.count) de \(maxAbout)").font(BT.caption1)
                    .foregroundStyle(aboutText.count >= maxAbout ? Color.errorRed : Color.inkMuted)
            }
        }
    }

    /// Un solo guardar para toda la Información general (Keyla, 20 Nov 2026).
    private var generalChanged: Bool {
        aboutText.trimmingCharacters(in: .whitespacesAndNewlines) != (biz?.about ?? "")
            || contactText.trimmingCharacters(in: .whitespaces) != (biz?.contact ?? "")
            || categoriesChanged
    }

    @ViewBuilder
    private var generalSaveBar: some View {
        if generalChanged {
            HStack(spacing: 8) {
                Button {
                    aboutText = biz?.about ?? ""
                    contactText = biz?.contact ?? ""
                    mainCategory = savedMain; extraCategories = savedExtra
                    showAllCategories = false
                    aboutFocused = false
                } label: {
                    Text("Cancelar").font(BT.footnoteBold).foregroundStyle(Color.brand)
                        .frame(maxWidth: .infinity).frame(height: 44).background(Color.sageTint, in: Capsule())
                }
                Button {
                    let about = aboutText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let contact = contactText.trimmingCharacters(in: .whitespaces)
                    update { $0.about = about.isEmpty ? nil : about; $0.contact = contact }
                    Task { await saveCategories() }
                    // Al servidor: la página del lugar muestra la descripción (Keyla, 26 Nov 2026).
                    if isLinked { Task { await pushProfile(about: about.isEmpty ? nil : about, contact: contact.isEmpty ? nil : contact) } }
                    aboutText = about; contactText = contact
                    aboutFocused = false
                    generalSavedNote = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { generalSavedNote = false }
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    Haptic.success()
                } label: {
                    Text("Guardar cambios").font(BT.footnoteBold).foregroundStyle(Color.inkInverse)
                        .frame(maxWidth: .infinity).frame(height: 44).background(Color.brand, in: Capsule())
                }
            }
            .padding(.top, 4)
            .transition(.opacity)
        } else if generalSavedNote {
            Text("Cambios guardados.").font(BT.footnoteBold).foregroundStyle(Color.success)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
                .transition(.opacity)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }

    /// «Agrega tu WhatsApp» → «agrega tu WhatsApp»: solo la primera letra en minúscula.
    static func sentenceCase(_ s: String) -> String {
        guard let f = s.first else { return s }
        return f.lowercased() + s.dropFirst()
    }

    private var contactCard: some View {
        subsection("Contacto", icon: "phone") {
            TextField("WhatsApp, ej. 987654321", text: $contactText)
                .keyboardType(.phonePad)
                .font(BT.callout).padding(.horizontal, 14).frame(height: 44)
                .background(Color.canvas, in: Capsule())
        }
    }

    // Horario en acordeón (Keyla, 20 Nov 2026): cerrado muestra un resumen;
    // abierto muestra los 7 días; "Editar horario" permite cambiarlo y se guarda una sola vez.
    private var hoursCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { hoursExpanded.toggle() }
                if !hoursExpanded { hoursEditing = false }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "clock").buddyFont(15, .semibold).foregroundStyle(Color.brand)
                        .frame(width: 34, height: 34).background(Color.paleSage, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Horario de atención").font(BT.headline).foregroundStyle(Color.ink)
                        Text(hoursEditing ? HoursSummary.text(draftHours) : (savedHours == nil ? "Sin horario · toca para agregarlo" : HoursSummary.text(hours)))
                            .font(BT.footnote).foregroundStyle(Color.inkMuted)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down")
                        .buddyFont(13, .bold).foregroundStyle(Color.brand)
                        .rotationEffect(.degrees(hoursExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(hoursExpanded ? "Ocultar días" : "Ver días")

            if hoursExpanded {
                if hoursEditing { hoursEditor } else { hoursReadOnly }
            }
        }
        .padding(14)
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
        .cardShadow()
    }

    private var hoursReadOnly: some View {
        VStack(spacing: 0) {
            ForEach(hours) { d in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(DayHours.names[d.day]).font(BT.footnoteBold).foregroundStyle(Color.ink)
                        Text(d.open ? "\(HoursSummary.time(d.from)) – \(HoursSummary.time(d.to))" : "Sin atención")
                            .font(BT.footnote).foregroundStyle(Color.inkMuted)
                    }
                    Spacer()
                    Text(d.open ? "Abierto" : "Cerrado").buddyFont(12, .semibold)
                        .foregroundStyle(d.open ? Color.brand : Color.inkMuted)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(d.open ? Color.sageTint : Color.surfaceRaised, in: Capsule())
                }
                .padding(.vertical, 8)
                if d.day < 6 { Divider().overlay(Color.hairline) }
            }
            Button {
                draftHours = hours
                withAnimation { hoursEditing = true }
            } label: {
                Text(savedHours == nil ? "Agregar horario" : "Editar horario").font(BT.footnoteBold).foregroundStyle(Color.brand)
                    .frame(maxWidth: .infinity).frame(height: 44).background(Color.sageTint, in: Capsule())
            }
            .padding(.top, 8)
        }
    }

    private var firstOpenDraftDay: Int? { draftHours.first(where: \.open)?.day }

    private func copyHours(from src: DayHours) {
        withAnimation {
            for k in draftHours.indices where draftHours[k].open {
                draftHours[k].from = src.from
                draftHours[k].to = src.to
            }
        }
        Haptic.success()
    }

    private var hoursEditor: some View {
        VStack(spacing: 0) {
            ForEach($draftHours) { $d in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(DayHours.names[d.day]).font(BT.footnoteBold).foregroundStyle(Color.ink)
                        Spacer()
                        Text(d.open ? "Abierto" : "Cerrado").font(BT.caption1).foregroundStyle(Color.inkMuted)
                        Toggle("", isOn: $d.open).labelsHidden().tint(Color.brand)
                    }
                    if d.open {
                        HStack(spacing: 8) {
                            Text("De").font(BT.caption1).foregroundStyle(Color.inkMuted)
                            timePicker(d.from) { m in d.from = m }
                            Text("a").font(BT.caption1).foregroundStyle(Color.inkMuted)
                            timePicker(d.to) { m in d.to = m }
                            Spacer(minLength: 0)
                        }
                        if d.day == firstOpenDraftDay {
                            Button { copyHours(from: d) } label: {
                                Label("Copiar este horario a los demás días abiertos", systemImage: "doc.on.doc")
                                    .font(BT.caption1).foregroundStyle(Color.brand)
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 2)
                        }
                    }
                }
                .padding(.vertical, 8)
                if d.day < 6 { Divider().overlay(Color.hairline) }
            }
            HStack(spacing: 8) {
                Button { withAnimation { hoursEditing = false } } label: {
                    Text("Cancelar").font(BT.footnoteBold).foregroundStyle(Color.brand)
                        .frame(maxWidth: .infinity).frame(height: 44).background(Color.sageTint, in: Capsule())
                }
                Button {
                    if let bad = draftHours.first(where: { $0.open && $0.to <= $0.from }) {
                        errorText = "\(DayHours.names[bad.day]): la hora de cierre debe ser después de la de apertura."
                        return
                    }
                    errorText = nil
                    let saved = draftHours
                    updateMedia { h, _, _ in h = saved }
                    if isLinked, let spotId = loc?.spotId {
                        Task { await pushHours(spotId: spotId, hours: saved) }
                    }
                    Haptic.success()
                    withAnimation { hoursEditing = false }
                } label: {
                    Text("Guardar cambios").font(BT.footnoteBold).foregroundStyle(Color.inkInverse)
                        .frame(maxWidth: .infinity).frame(height: 44).background(Color.brand, in: Capsule())
                }
            }
            .padding(.top, 8)
        }
    }

    private func timePicker(_ minutes: Int, _ set: @escaping (Int) -> Void) -> some View {
        let date = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
        return DatePicker("", selection: Binding(get: { date }, set: { d in
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            set((c.hour ?? 0) * 60 + (c.minute ?? 0))
        }), displayedComponents: .hourAndMinute)
        .labelsHidden()
        .tint(Color.brand)
        .environment(\.locale, Locale(identifier: "es_PE"))   // 08:00, formato de 24 horas
    }

    private var photosCard: some View {
        subsection("Fotos del negocio", icon: "photo.on.rectangle") {
            let cols = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
            LazyVGrid(columns: cols, spacing: 8) {
                ForEach(photos, id: \.self) { f in
                    ZStack(alignment: .topTrailing) {
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay {
                                if let img = UIImage(contentsOfFile: BusinessMedia.url(f).path) {
                                    Image(uiImage: img).resizable().scaledToFill()
                                } else { Color.paleSage }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        Button { removePhoto(f) } label: {
                            Image(systemName: "xmark").buddyFont(11, .bold).foregroundStyle(Color.ink)
                                .frame(width: 26, height: 26).background(.ultraThinMaterial, in: Circle())
                        }
                        .padding(6)
                        .accessibilityLabel("Quitar foto")
                    }
                }
                if photos.count < maxPhotos {
                    PhotosPicker(selection: $photoItems, maxSelectionCount: maxPhotos - photos.count, matching: .images) {
                        // Mismo tamaño que las fotos de la grilla: cuadrado que llena la columna.
                        Color.sageTint
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                VStack(spacing: 6) {
                                    Image(systemName: "plus").buddyFont(20, .semibold)
                                    Text("Agregar").font(BT.caption1).lineLimit(1)
                                }
                                .foregroundStyle(Color.brand)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("\(photos.count) de \(maxPhotos). La primera será la portada.")
                .font(BT.caption1).foregroundStyle(Color.inkMuted)
        }
    }

    private var videosCard: some View {
        subsection("Videos", icon: "video") {
            ForEach(videos, id: \.self) { f in
                HStack(spacing: 10) {
                    Image(systemName: "play.rectangle.fill").buddyFont(22).foregroundStyle(Color.brand)
                    Text("Video \((videos.firstIndex(of: f) ?? 0) + 1)").font(BT.footnote).foregroundStyle(Color.ink)
                    Spacer()
                    Button { removeVideo(f) } label: {
                        Text("Quitar").font(BT.footnoteBold).foregroundStyle(Color.brand)
                            .padding(.horizontal, 12).frame(height: 32).background(Color.sageTint, in: Capsule())
                    }
                }
            }
            if videos.count < maxVideos {
                PhotosPicker(selection: $videoItems, maxSelectionCount: maxVideos - videos.count, matching: .videos) {
                    HStack(spacing: 8) {
                        if busy { ProgressView().tint(Color.brand) } else { Image(systemName: "plus").buddyFont(14, .bold) }
                        Text("Agregar video").font(BT.footnoteBold)
                    }
                    .foregroundStyle(Color.brand)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .background(Color.sageTint, in: Capsule())
                }
                .disabled(busy)
            }
            Text("Hasta \(maxVideos) videos cortos: cómo llegar, tu negocio, tu proceso.")
                .font(BT.caption1).foregroundStyle(Color.inkMuted)
        }
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        var added: [String] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let img = UIImage(data: data),
                  let jpg = img.limitedToMaxDimension(1600).jpegData(compressionQuality: 0.82) else { continue }
            let name = "photo-\(UUID().uuidString).jpg"
            do { try jpg.write(to: BusinessMedia.url(name)); added.append(name) } catch { errorText = "No pudimos guardar una foto." }
        }
        updateMedia { _, p, _ in p = (p ?? []) + added }
        photoItems = []
    }

    private func importVideos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        busy = true
        defer { busy = false }
        var added: [String] = []
        for item in items {
            if let movie = try? await item.loadTransferable(type: PickedMovie.self) {
                added.append(movie.url.lastPathComponent)
            } else { errorText = "No pudimos agregar un video." }
        }
        updateMedia { _, _, v in v = (v ?? []) + added }
        videoItems = []
    }

    private func removePhoto(_ f: String) {
        try? FileManager.default.removeItem(at: BusinessMedia.url(f))
        updateMedia { _, p, _ in p = (p ?? []).filter { $0 != f } }
    }
    private func removeVideo(_ f: String) {
        try? FileManager.default.removeItem(at: BusinessMedia.url(f))
        updateMedia { _, _, v in v = (v ?? []).filter { $0 != f } }
    }
}


// MARK: – Negocio · Entrada (tablero «Negocio · Entrada (precio al llegar)», 3 Dic 2026)

struct BusinessEntryScreen: View {
    let spotId: String
    let farmId: String
    let businessName: String
    var onSaved: (EntryInfo) -> Void = { _ in }

    @State private var saved: EntryInfo? = nil
    @State private var charges = false
    @State private var rates: [EntryInfo.Rate] = []
    @State private var includes: [String] = []
    @State private var customIncludes: [String] = []
    @State private var loading = true
    @State private var saving = false
    @State private var savedNote = false
    @State private var errorText: String? = nil
    @State private var writingOther = false
    @State private var otherText = ""
    @Environment(\.dismiss) private var dismiss

    private static let suggested = ["Recorrido", "Una taza de café", "Guía", "Estacionamiento", "Baños"]

    private var current: EntryInfo {
        EntryInfo(charges: charges, rates: charges ? rates : [], includes: charges ? includes : [])
    }
    private var changed: Bool {
        guard let s = saved else { return charges }   // sin dato guardado: cuenta como cambio si elige «Sí»
        return !(s.charges == current.charges && s.includes == current.includes
                 && s.rates.map { [$0.name, $0.note ?? "", String($0.price)] } == current.rates.map { [$0.name, $0.note ?? "", String($0.price)] })
    }
    private var canSave: Bool { !charges || (!rates.isEmpty && rates.allSatisfy { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                BusinessScreenHeader(eyebrow: businessName, title: "Entrada")
                if loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("¿Cobras entrada a los visitantes?").buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                        segmented
                    }
                    if charges {
                        ratesSection
                        includesSection
                    }
                    infoNote
                    if charges, let from = current.fromPrice ?? (rates.isEmpty ? nil : 0) { preview(from) }
                    if let errorText { Text(errorText).font(BT.footnote).foregroundStyle(Color.errorRed) }
                }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 140)
        }
        .safeAreaInset(edge: .bottom) { saveBar.liftsAboveKeyboard() }
        .background(Color.lienzo.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .task { await load() }
        .alert("¿Qué más incluye?", isPresented: $writingOther) {
            TextField("Por ejemplo: degustación", text: $otherText)
            Button("Agregar") {
                let t = otherText.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty, !includes.contains(t) { includes.append(t); if !Self.suggested.contains(t) { customIncludes.append(t) } }
                otherText = ""
            }
            Button("Cancelar", role: .cancel) { otherText = "" }
        }
    }

    private var segmented: some View {
        HStack(spacing: 0) {
            ForEach([false, true], id: \.self) { v in
                Button { withAnimation(.easeOut(duration: 0.15)) { charges = v } } label: {
                    Text(v ? "Sí, cobro entrada" : "No, es gratis")
                        .buddyFont(14, charges == v ? .bold : .semibold)
                        .foregroundStyle(charges == v ? Color.verde900 : Color.inkMuted)
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .background(charges == v ? Color.white : Color.clear, in: Capsule())
                        .shadow(color: .black.opacity(charges == v ? 0.08 : 0), radius: 2, y: 1)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(charges == v ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Color(hex: "E6E4DC"), in: Capsule())
    }

    private var ratesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Tarifas").buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                Text("Puedes tener una sola o varias (adultos, niños, estudiantes…).").buddyFont(12).foregroundStyle(Color.inkMuted)
            }
            ForEach($rates) { $r in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        TextField("Nombre (Adultos, Niños…)", text: $r.name).buddyFont(14, .bold).foregroundStyle(Color.verde900)
                        TextField("Para quién (opcional)", text: Binding(get: { r.note ?? "" }, set: { r.note = $0.isEmpty ? nil : $0 }))
                            .buddyFont(12).foregroundStyle(Color.inkMuted)
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 4) {
                        Text("S/").buddyFont(15, .bold).foregroundStyle(Color.inkMuted)
                        TextField("0.00", value: $r.price, format: .number.precision(.fractionLength(2)))
                            .keyboardType(.decimalPad).buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                            .frame(width: 64).multilineTextAlignment(.trailing)
                    }
                    .padding(.horizontal, 12).frame(height: 40)
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.border))
                    Menu {
                        Button("Eliminar tarifa", role: .destructive) { rates.removeAll { $0.id == r.id } }
                    } label: {
                        Image(systemName: "ellipsis").buddyFont(14, .bold).foregroundStyle(Color.verde900)
                            .frame(width: 32, height: 32).background(Color.lienzo, in: Circle())
                    }
                    .accessibilityLabel("Opciones de \(r.name)")
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
            }
            Button { rates.append(EntryInfo.Rate(name: rates.isEmpty ? "Adultos" : "", note: nil, price: 0)) } label: {
                HStack(spacing: 6) { Image(systemName: "plus").buddyFont(14, .bold); Text("Agregar tarifa").buddyFont(14, .bold) }
                    .foregroundStyle(Color.verde900).frame(maxWidth: .infinity).frame(height: 46)
                    .overlay(Capsule().strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
            }
            .buttonStyle(.plain)
        }
    }

    private var includesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            (Text("¿Qué incluye? ").font(.system(size: 15, weight: .heavy)) + Text("(opcional)").font(.system(size: 15, weight: .medium)).foregroundColor(Color.inkMuted))
                .foregroundStyle(Color.verde900)
            FlowLayout(spacing: 8) {
                ForEach(Self.suggested + customIncludes, id: \.self) { t in
                    let on = includes.contains(t)
                    Button { if on { includes.removeAll { $0 == t } } else { includes.append(t) } } label: {
                        HStack(spacing: 5) {
                            if on { Image(systemName: "checkmark").buddyFont(11, .heavy) }
                            Text(t).buddyFont(13, on ? .bold : .semibold)
                        }
                        .foregroundStyle(on ? Color.white : Color.verde900)
                        .padding(.horizontal, 13).frame(height: 36)
                        .background(on ? Color.verde900 : Color.white, in: Capsule())
                        .overlay(Capsule().strokeBorder(on ? Color.clear : Color.border))
                    }
                    .buttonStyle(.plain)
                }
                Button { writingOther = true } label: {
                    Text("+ Escribir otro").buddyFont(13, .semibold).foregroundStyle(Color.verde900)
                        .padding(.horizontal, 13).frame(height: 36)
                        .background(Color.white, in: Capsule()).overlay(Capsule().strokeBorder(Color.border))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var infoNote: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle").buddyFont(16).foregroundStyle(Color.verde900)
            Text("La entrada se paga al llegar, sin reserva. Si tu visita necesita fecha y hora (por ejemplo, un tour guiado), créala como servicio en «Productos y servicios».")
                .buddyFont(13).foregroundStyle(Color.verde900).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: "E3ECE4"), in: RoundedRectangle(cornerRadius: 16))
    }

    private func preview(_ from: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ASÍ LO VERÁN").buddyFont(11, .bold).tracking(1.2).foregroundStyle(Color.terracota600)
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "ticket").buddyFont(12)
                    Text(from == 0 ? "Entrada gratis" : "Entrada desde \(EntryInfo.money(from))").buddyFont(12, .bold)
                }
                .foregroundStyle(Color.verde900).padding(.horizontal, 10).frame(height: 28)
                .background(Color.white, in: Capsule())
                Text("en tu ficha").buddyFont(12).foregroundStyle(Color.inkMuted)
            }
        }
    }

    private var saveBar: some View {
        let enabled = changed && canSave && !saving && !loading
        return VStack(spacing: 8) {
            if savedNote && !changed { Text("Guardado.").buddyFont(12).foregroundStyle(Color.inkMuted) }
            else if charges && rates.isEmpty { Text("Agrega al menos una tarifa.").buddyFont(12).foregroundStyle(Color.inkMuted) }
            Button { Task { await save() } } label: {
                Text(saving ? "Guardando…" : "Guardar cambios").buddyFont(16, .bold).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(enabled ? Color.verde900 : Color.verde900.opacity(0.35), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 12)
        .background(Color.white.shadow(.drop(color: .black.opacity(0.06), radius: 8, y: -4)),
                    in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
    }

    private func load() async {
        defer { loading = false }
        guard let info = try? await APIClient.shared.fetchSpotInfo(spotId: spotId) else { return }
        if let e = info.entry {
            saved = e; charges = e.charges; rates = e.rates; includes = e.includes
            customIncludes = e.includes.filter { !Self.suggested.contains($0) }
        }
    }

    private func save() async {
        saving = true; errorText = nil
        defer { saving = false }
        let e = current
        do {
            try await APIClient.shared.saveSpotEntry(spotId: spotId, farmId: farmId, entry: e)
            saved = e; savedNote = true; Haptic.success(); onSaved(e)
            // Al guardar vuelve solo al panel (Keyla, 3 Dic 2026).
            dismiss()
        } catch {
            errorText = "No se pudo guardar. Revisa tu conexión e inténtalo de nuevo."; Haptic.error()
        }
    }
}


// MARK: – Negocio · Lugar turístico (tableros «desactivado» y «activado», Keyla 3 Dic 2026)
// Mismas piezas que «Entrada»: encabezado, segmentado, chips, nota verde, «Así lo verán» y barra de guardar.

struct BusinessTouristScreen: View {
    let spotId: String
    let farmId: String
    let businessName: String
    /// Entrada guardada en su propia fila: solo se muestra en la vista previa.
    var entry: EntryInfo? = nil
    var onSaved: (String?) -> Void = { _ in }

    typealias Draft = APIClient.TouristDraft
    @State private var loadedEntry: EntryInfo? = nil
    @State private var saved = Draft()
    @State private var d = Draft()
    @State private var customKinds: [String] = []
    @State private var customBring: [String] = []
    @State private var walkText = ""
    @State private var loading = true
    @State private var saving = false
    @State private var errorText: String? = nil
    @State private var writingKind = false
    @State private var writingBring = false
    @State private var otherText = ""
    @State private var showHowToGet = false
    @Environment(\.dismiss) private var dismiss

    private static let kinds = ["Mirador", "Catarata", "Sendero", "Laguna", "Cueva"]
    private static let bringSuggested = ["Zapatillas cómodas", "Repelente", "Agua", "Ropa de lluvia", "Bloqueador"]
    private static let difficulties = [("facil", "Fácil"), ("moderada", "Media"), ("dificil", "Difícil")]
    private static let bestTimes = ["Mañana", "Tarde", "Todo el día"]

    private var current: Draft {
        var c = d
        c.walkMinutes = Int(walkText.trimmingCharacters(in: .whitespaces))
        c.safetyNote = c.safetyNote?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        return c
    }
    private var changed: Bool { current != saved }
    private var canSave: Bool { !d.enabled || d.kind != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                BusinessScreenHeader(eyebrow: businessName, title: "Lugar turístico")
                if loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) } else {
                    switchCard
                    if d.enabled {
                        kindSection
                        factsSection
                        bringSection
                        safetySection
                        note("La entrada se edita en «Entrada» y la descripción en «Descripción y categoría». Aquí no se repiten.")
                        preview
                    } else {
                        unlocksCard
                        note("Mientras esté desactivado, apareces como negocio (pin verde). Tu entrada, productos y servicios no cambian.")
                    }
                    if let errorText { Text(errorText).font(BT.footnote).foregroundStyle(Color.errorRed) }
                }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 140)
        }
        .safeAreaInset(edge: .bottom) { saveBar.liftsAboveKeyboard() }
        .background(Color.lienzo.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .task { await load() }
        .navigationDestination(isPresented: $showHowToGet) {
            BusinessHowToGetScreen(spotId: spotId, farmId: farmId, businessName: businessName)
        }
        .alert("Tipo de lugar", isPresented: $writingKind) {
            TextField("Por ejemplo: bosque", text: $otherText)
            Button("Agregar") {
                if let t = otherText.trimmingCharacters(in: .whitespaces).nonEmpty {
                    if !Self.kinds.contains(t) && !customKinds.contains(t) { customKinds.append(t) }
                    d.kind = t
                }
                otherText = ""
            }
            Button("Cancelar", role: .cancel) { otherText = "" }
        }
        .alert("¿Qué más llevar?", isPresented: $writingBring) {
            TextField("Por ejemplo: linterna", text: $otherText)
            Button("Agregar") {
                if let t = otherText.trimmingCharacters(in: .whitespaces).nonEmpty, !d.bring.contains(t) {
                    d.bring.append(t)
                    if !Self.bringSuggested.contains(t) { customBring.append(t) }
                }
                otherText = ""
            }
            Button("Cancelar", role: .cancel) { otherText = "" }
        }
    }

    // MARK: Interruptor

    private var switchCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "mountain.2").buddyFont(20).foregroundStyle(Color.terracota600)
                    .frame(width: 44, height: 44).background(Color(hex: "FBE7DA"), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mi negocio es un lugar turístico").buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                    Text(d.enabled ? "Activado" : "Desactivado").buddyFont(12, d.enabled ? .bold : .regular)
                        .foregroundStyle(d.enabled ? Color.success : Color.inkMuted)
                }
                Spacer(minLength: 4)
                Toggle("Mi negocio es un lugar turístico", isOn: Binding(get: { d.enabled },
                                                                          set: { v in withAnimation(.easeOut(duration: 0.15)) { d.enabled = v } }))
                    .labelsHidden().tint(Color.success)
            }
            Text("Actívalo si los viajeros vienen a conocer el lugar, no solo a comprar. Por ejemplo, un mirador, una catarata o un sendero dentro de tu terreno.")
                .buddyFont(13).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(d.enabled ? Color.success : Color.clear, lineWidth: 2))
    }

    private var unlocksCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Al activarlo podrás completar:").buddyFont(13, .bold).foregroundStyle(Color.verde900)
            ForEach(["Tipo de lugar", "Caminata, dificultad y mejor momento", "Qué llevar y avisos de seguridad"], id: \.self) { t in
                HStack(spacing: 10) {
                    Circle().fill(Color.border).frame(width: 6, height: 6)
                    Text(t).buddyFont(14).foregroundStyle(Color.inkMuted)
                }
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
    }

    // MARK: Campos

    private func title(_ t: String, optional: Bool = false, subtitle: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            (Text(t).font(.system(size: 15, weight: .heavy))
             + (optional ? Text(" (opcional)").font(.system(size: 15, weight: .medium)).foregroundColor(Color.inkMuted) : Text("")))
                .foregroundStyle(Color.verde900)
            if let subtitle { Text(subtitle).buddyFont(12).foregroundStyle(Color.inkMuted) }
        }
    }

    private func chip(_ t: String, on: Bool, check: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if check && on { Image(systemName: "checkmark").buddyFont(11, .heavy) }
                Text(t).buddyFont(13, on ? .bold : .semibold)
            }
            .foregroundStyle(on ? Color.white : Color.verde900)
            .padding(.horizontal, 13).frame(height: 36)
            .background(on ? Color.verde900 : Color.white, in: Capsule())
            .overlay(Capsule().strokeBorder(on ? Color.clear : Color.border))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var kindSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Tipo de lugar")
            FlowLayout(spacing: 8) {
                ForEach(Self.kinds + customKinds, id: \.self) { k in chip(k, on: d.kind == k) { d.kind = k } }
                chip("+ Otro", on: false) { writingKind = true }
            }
        }
    }

    private func segmented<T: Hashable>(_ options: [(T, String)], selection: Binding<T?>) -> some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, label in
                let on = selection.wrappedValue == value
                Button { withAnimation(.easeOut(duration: 0.15)) { selection.wrappedValue = on ? nil : value } } label: {
                    Text(label).buddyFont(13, on ? .bold : .semibold)
                        .foregroundStyle(on ? Color.verde900 : Color.inkMuted)
                        .frame(maxWidth: .infinity).frame(height: 40)
                        .background(on ? Color.white : Color.clear, in: Capsule())
                        .shadow(color: .black.opacity(on ? 0.08 : 0), radius: 2, y: 1)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Color(hex: "E6E4DC"), in: Capsule())
    }

    private var factsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Datos para la visita", subtitle: "Aparecen como recuadros arriba de tu ficha.")
            VStack(alignment: .leading, spacing: 8) {
                Text("Caminata desde la entrada").buddyFont(13, .bold).foregroundStyle(Color.verde900)
                HStack {
                    TextField("0", text: $walkText).keyboardType(.numberPad).buddyFont(15, .bold).foregroundStyle(Color.verde900)
                    Text("min").buddyFont(13, .semibold).foregroundStyle(Color.inkMuted)
                }
                .padding(.horizontal, 14).frame(height: 48)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.border))
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Dificultad").buddyFont(13, .bold).foregroundStyle(Color.verde900)
                segmented(Self.difficulties, selection: $d.difficulty)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Mejor momento").buddyFont(13, .bold).foregroundStyle(Color.verde900)
                segmented(Self.bestTimes.map { ($0, $0) }, selection: $d.bestTime)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("¿Hay señal de celular?").buddyFont(13, .bold).foregroundStyle(Color.verde900)
                segmented([(true, "Sí"), (false, "No")], selection: $d.hasSignal)
            }
        }
    }

    /// Los pasos viven en Ubicación → Cómo llegar (Keyla, 3 Dic 2026): aquí solo se enlaza.
    private var howToGetLink: some View {
        Button { showHowToGet = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").buddyFont(17).foregroundStyle(Color.verde900)
                    .frame(width: 40, height: 40).background(Color.paleSage, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cómo llegar").buddyFont(15, .bold).foregroundStyle(Color.verde900)
                    Text("Se edita en Ubicación, para cualquier negocio.").buddyFont(12).foregroundStyle(Color.inkMuted)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").buddyFont(13, .semibold).foregroundStyle(Color.inkMuted)
            }
            .padding(14)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.pressable)
    }

    private var bringSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Qué llevar", optional: true)
            FlowLayout(spacing: 8) {
                ForEach(Self.bringSuggested + customBring, id: \.self) { t in
                    let on = d.bring.contains(t)
                    chip(t, on: on, check: true) { if on { d.bring.removeAll { $0 == t } } else { d.bring.append(t) } }
                }
                chip("+ Escribir otro", on: false) { writingBring = true }
            }
        }
    }

    private var safetySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Aviso de seguridad", optional: true)
            TextField("Ej.: el sendero se pone resbaloso cuando llueve.",
                      text: Binding(get: { d.safetyNote ?? "" }, set: { d.safetyNote = String($0.prefix(200)) }), axis: .vertical)
                .lineLimit(3...6).buddyFont(14).foregroundStyle(Color.verde900)
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(minHeight: 72, alignment: .topLeading)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.border))
        }
    }

    private func note(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle").buddyFont(16).foregroundStyle(Color.verde900)
            Text(text).buddyFont(13).foregroundStyle(Color.verde900).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: "E3ECE4"), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: Así lo verán

    private var entryLabel: String {
        guard let e = loadedEntry ?? entry else { return "—" }
        guard e.charges, let from = e.fromPrice else { return "Gratis" }
        return (e.rates.count > 1 ? "Desde " : "") + EntryInfo.money(from)
    }

    private var preview: some View {
        let c = current
        let facts: [(String, String, String)] = [
            ("ticket", "Entrada", entryLabel),
            ("figure.walk", "Caminata", c.walkMinutes.map { "\($0) min" } ?? "—"),
            ("mountain.2", "Dificultad", c.difficulty.map(APIClient.VisitInfo.label(difficulty:)) ?? "—"),
            ("sun.max", "Mejor momento", c.bestTime ?? "—"),
        ]
        return VStack(alignment: .leading, spacing: 8) {
            Text("ASÍ LO VERÁN").buddyFont(11, .bold).tracking(1.2).foregroundStyle(Color.terracota600)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("LUGAR TURÍSTICO · \((c.kind ?? "[tipo]").uppercased())").buddyFont(11, .bold).tracking(1.2).foregroundStyle(Color.terracota600)
                    Text(businessName).buddyFont(20, .heavy).foregroundStyle(Color.verde900)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(facts, id: \.1) { icon, label, value in
                        HStack(spacing: 8) {
                            Image(systemName: icon).buddyFont(15).foregroundStyle(Color.verde900).frame(width: 18)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(label).buddyFont(11).foregroundStyle(Color.inkMuted)
                                Text(value).buddyFont(13, .heavy).foregroundStyle(Color.verde900).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10).background(Color.lienzo, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                HStack(spacing: 6) {
                    Circle().fill(Color(hex: "E8894E")).frame(width: 12, height: 12)
                    Text("En el mapa, con pin de lugar turístico").buddyFont(12).foregroundStyle(Color.inkMuted)
                }
            }
            .padding(14)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    // MARK: Guardar

    private var saveBar: some View {
        let enabled = changed && canSave && !saving && !loading
        return VStack(spacing: 8) {
            if d.enabled && d.kind == nil { Text("Elige el tipo de lugar.").buddyFont(12).foregroundStyle(Color.inkMuted) }
            Button { Task { await save() } } label: {
                Text(saving ? "Guardando…" : "Guardar cambios").buddyFont(16, .bold).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(enabled ? Color.verde900 : Color.verde900.opacity(0.35), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 12)
        .background(Color.white.shadow(.drop(color: .black.opacity(0.06), radius: 8, y: -4)),
                    in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
    }

    private func load() async {
        defer { loading = false }
        async let infoReq = try? APIClient.shared.fetchSpotInfo(spotId: spotId)
        async let visitReq = try? APIClient.shared.fetchVisitInfo(spotId: spotId)
        let (info, visit) = await (infoReq, visitReq)
        loadedEntry = info?.entry
        var s = Draft()
        s.enabled = info?.touristKind != nil
        s.kind = info?.touristKind
        if let v = visit ?? nil {
            s.walkMinutes = v.walkMinutes; s.difficulty = v.difficulty; s.bestTime = v.bestTime
            s.hasSignal = v.hasSignal; s.bring = v.bring; s.safetyNote = v.safetyNote
        }
        if let k = s.kind, !Self.kinds.contains(k) { customKinds = [k] }
        customBring = s.bring.filter { !Self.bringSuggested.contains($0) }
        walkText = s.walkMinutes.map(String.init) ?? ""
        saved = s; d = s
    }

    private func save() async {
        saving = true; errorText = nil
        defer { saving = false }
        let c = current
        do {
            try await APIClient.shared.saveSpotTourist(spotId: spotId, farmId: farmId, draft: c)
            saved = c; Haptic.success(); onSaved(c.enabled ? c.kind : nil)
            dismiss()   // vuelve solo al panel, como «Entrada»
        } catch {
            errorText = "No se pudo guardar. Revisa tu conexión e inténtalo de nuevo."; Haptic.error()
        }
    }
}


// MARK: – Negocio · Ubicación → Cómo llegar (tableros «Negocio · Cómo llegar» y «Nuevo paso», Keyla 3 Dic 2026)
// Para cualquier negocio, no solo lugares turísticos. Punto de partida + pasos; el último paso lo arma
// la app con la ubicación y la referencia (no se escribe dos veces). Mismas piezas que «Lugar turístico».

struct BusinessHowToGetScreen: View {
    let spotId: String
    let farmId: String
    let businessName: String
    var coordinate: CLLocationCoordinate2D? = nil

    typealias Step = APIClient.VisitInfo.Step

    private static let starts = ["Plaza de Villa Rica", "Terminal de buses"]

    @State private var start: String? = nil
    @State private var steps: [Step] = []
    @State private var savedStart: String? = nil
    @State private var savedSteps: [Step] = []
    @State private var customStart: String? = nil
    @State private var reference: String? = nil
    @State private var loading = true
    @State private var saving = false
    @State private var errorText: String? = nil
    @State private var writingStart = false
    @State private var otherText = ""
    @State private var stepRoute: StepRoute? = nil
    /// Carga una sola vez: al volver de «Paso» la pantalla reaparece y .task correría
    /// otra vez, borrando lo que el negocio acaba de agregar (bug hallado por el e2e, 3 Dic 2026).
    @State private var didLoad = false
    @Environment(\.dismiss) private var dismiss

    struct StepRoute: Hashable { let index: Int }   // -1 = paso nuevo

    private var changed: Bool { start != savedStart || steps != savedSteps }
    private var missing: String? { !steps.isEmpty && start == nil ? "Elige el punto de partida." : nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                BusinessScreenHeader(eyebrow: businessName, title: "Cómo llegar")
                if loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) } else {
                    Text("Explica a los viajeros cómo llegar, paso a paso. Es opcional: si tu negocio es fácil de encontrar, basta con tu ubicación.")
                        .buddyFont(14).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                    startSection
                    stepsSection
                    lastStep
                    note("El aviso de señal y lo que deben llevar se configuran en «Lugar turístico», solo si lo tienes activado.")
                    preview
                    if let errorText { Text(errorText).font(BT.footnote).foregroundStyle(Color.errorRed) }
                }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 140)
        }
        .safeAreaInset(edge: .bottom) { saveBar.liftsAboveKeyboard() }
        .background(Color.lienzo.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .task { await load() }
        .navigationDestination(item: $stepRoute) { r in
            BusinessHowToGetStepScreen(businessName: businessName, number: r.index >= 0 ? r.index + 1 : steps.count + 1,
                                       step: r.index >= 0 && r.index < steps.count ? steps[r.index] : nil) { st in
                if r.index >= 0 && r.index < steps.count { steps[r.index] = st } else { steps.append(st) }
            }
            // Al volver, limpia la ruta: si se queda guardada, el mismo botón ya no vuelve a abrir.
            .onDisappear { stepRoute = nil }
        }
        .alert("Punto de partida", isPresented: $writingStart) {
            TextField("Por ejemplo: Mercado municipal", text: $otherText)
            Button("Agregar") {
                if let t = otherText.trimmingCharacters(in: .whitespaces).nonEmpty {
                    let t = String(t.prefix(60))
                    if !Self.starts.contains(t) { customStart = t }
                    start = t
                }
                otherText = ""
            }
            Button("Cancelar", role: .cancel) { otherText = "" }
        }
    }

    // MARK: Campos

    private func title(_ t: String, subtitle: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(t).font(.system(size: 15, weight: .heavy)).foregroundStyle(Color.verde900)
            if let subtitle { Text(subtitle).buddyFont(12).foregroundStyle(Color.inkMuted) }
        }
    }

    private func chip(_ t: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).buddyFont(13, on ? .bold : .semibold)
                .foregroundStyle(on ? Color.white : Color.verde900)
                .padding(.horizontal, 13).frame(height: 36)
                .background(on ? Color.verde900 : Color.white, in: Capsule())
                .overlay(Capsule().strokeBorder(on ? Color.clear : Color.border))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var startSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Punto de partida", subtitle: "Desde dónde empieza la explicación.")
            FlowLayout(spacing: 8) {
                ForEach(Self.starts + (customStart.map { [$0] } ?? []), id: \.self) { s in
                    chip(s, on: start == s) { start = start == s ? nil : s }
                }
                chip("+ Otro", on: false) { writingStart = true }
            }
        }
    }

    private var stepsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Pasos")
            ForEach(Array(steps.enumerated()), id: \.offset) { i, st in
                HStack(spacing: 12) {
                    Text("\(i + 1)").buddyFont(13, .heavy).foregroundStyle(.white)
                        .frame(width: 28, height: 28).background(Color.verde900, in: Circle())
                    VStack(alignment: .leading, spacing: 1) {
                        Text(st.title).buddyFont(14, .bold).foregroundStyle(Color.verde900)
                        if let sum = st.summary { Text(sum).buddyFont(12).foregroundStyle(Color.inkMuted) }
                    }
                    Spacer(minLength: 4)
                    Menu {
                        Button("Editar") { stepRoute = StepRoute(index: i) }
                        if i > 0 { Button("Subir") { withAnimation { steps.swapAt(i, i - 1) } } }
                        if i < steps.count - 1 { Button("Bajar") { withAnimation { steps.swapAt(i, i + 1) } } }
                        Button("Eliminar paso", role: .destructive) { withAnimation { _ = steps.remove(at: i) } }
                    } label: {
                        Image(systemName: "ellipsis").buddyFont(14, .bold).foregroundStyle(Color.verde900)
                            .frame(width: 32, height: 32).background(Color.lienzo, in: Circle())
                    }
                    .accessibilityLabel("Opciones del paso \(i + 1)")
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
            }
            if steps.count < 5 {
                Button { stepRoute = StepRoute(index: -1) } label: {
                    HStack(spacing: 6) { Image(systemName: "plus").buddyFont(14, .bold); Text("Agregar paso").buddyFont(14, .bold) }
                        .foregroundStyle(Color.verde900).frame(maxWidth: .infinity).frame(height: 46)
                        .overlay(Capsule().strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var lastStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Último paso", subtitle: "Lo armamos con tu ubicación y referencia.")
            HStack(spacing: 12) {
                LocationPin(size: 13, color: .white)
                    .frame(width: 28, height: 28).background(Color(hex: "C8642F"), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(businessName).buddyFont(14, .bold).foregroundStyle(Color.verde900)
                    Text(reference?.nonEmpty ?? "Sin referencia todavía").buddyFont(12).foregroundStyle(Color.inkMuted)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func note(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle").buddyFont(16).foregroundStyle(Color.verde900)
            Text(text).buddyFont(13).foregroundStyle(Color.verde900).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: "E3ECE4"), in: RoundedRectangle(cornerRadius: 16))
    }

    /// La misma tarjeta que ve el viajero en la ficha.
    private var preview: some View {
        var v = APIClient.VisitInfo.empty
        v.startPoint = start
        return VStack(alignment: .leading, spacing: 8) {
            Text("ASÍ LO VERÁN").buddyFont(11, .bold).tracking(1.2).foregroundStyle(Color.terracota600)
            Text("En tu ficha, sección «Cómo llegar», con el mapa pequeño.").buddyFont(12).foregroundStyle(Color.inkMuted)
            TouristHowToGet(visit: v.withSteps(steps), placeName: businessName, showsTitle: false,
                            coordinate: coordinate, reference: reference)
                .allowsHitTesting(false)
        }
    }

    private var saveBar: some View {
        let enabled = changed && missing == nil && !saving && !loading
        return VStack(spacing: 8) {
            if changed, let missing { Text(missing).buddyFont(12).foregroundStyle(Color.inkMuted) }
            Button { Task { await save() } } label: {
                Text(saving ? "Guardando…" : "Guardar cambios").buddyFont(16, .bold).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(enabled ? Color.verde900 : Color.verde900.opacity(0.35), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 12)
        .background(Color.white.shadow(.drop(color: .black.opacity(0.06), radius: 8, y: -4)),
                    in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
    }

    private func load() async {
        guard !didLoad else { return }
        didLoad = true
        defer { loading = false }
        async let infoReq = try? APIClient.shared.fetchSpotInfo(spotId: spotId)
        async let visitReq = try? APIClient.shared.fetchVisitInfo(spotId: spotId)
        let (info, visit) = await (infoReq, visitReq)
        reference = info?.reference
        let v = visit ?? nil
        savedSteps = v?.steps ?? []
        savedStart = savedSteps.isEmpty ? nil : v?.startPoint
        if let s = savedStart, !Self.starts.contains(s) { customStart = s }
        steps = savedSteps; start = savedStart
    }

    private func save() async {
        saving = true; errorText = nil
        defer { saving = false }
        do {
            try await APIClient.shared.saveHowToGet(spotId: spotId, farmId: farmId, startPoint: start, steps: steps)
            savedSteps = steps; savedStart = start; Haptic.success()
            dismiss()
        } catch {
            errorText = "No se pudo guardar. Revisa tu conexión e inténtalo de nuevo."; Haptic.error()
        }
    }
}

extension APIClient.VisitInfo {
    /// Sin «Hay señal de celular»: ese dato solo se muestra si el negocio es lugar turístico.
    var withoutSignal: APIClient.VisitInfo {
        APIClient.VisitInfo(entryFee: entryFee, walkMinutes: walkMinutes, difficulty: difficulty, bestTime: bestTime,
                            steps: steps, bring: bring, safetyNote: safetyNote, hasSignal: nil, reviewedAt: reviewedAt,
                            hours: hours, alwaysOpen: alwaysOpen, startPoint: startPoint)
    }
    func withSteps(_ s: [Step]) -> APIClient.VisitInfo {
        APIClient.VisitInfo(entryFee: entryFee, walkMinutes: walkMinutes, difficulty: difficulty, bestTime: bestTime,
                            steps: s, bring: bring, safetyNote: safetyNote, hasSignal: hasSignal, reviewedAt: reviewedAt,
                            hours: hours, alwaysOpen: alwaysOpen, startPoint: startPoint)
    }
}

/// Tablero «Negocio · Cómo llegar · Nuevo paso»: qué hace el viajero, cómo, tiempo y costo opcional.
/// Pantalla completa (sin hojas, good-design-rules).
struct BusinessHowToGetStepScreen: View {
    let businessName: String
    let number: Int
    let step: APIClient.VisitInfo.Step?
    let onSave: (APIClient.VisitInfo.Step) -> Void

    @State private var what = ""
    @State private var mode: String? = nil
    @State private var minutes = ""
    @State private var cost = ""
    @Environment(\.dismiss) private var dismiss

    private var minutesValue: Int? { Int(minutes.trimmingCharacters(in: .whitespaces)).flatMap { (1...600).contains($0) ? $0 : nil } }
    private var costValue: Double? { Double(cost.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) }
    private var missing: String? {
        if what.trimmingCharacters(in: .whitespaces).isEmpty { return "Escribe qué hace el viajero." }
        if !minutes.isEmpty && minutesValue == nil { return "Escribe los minutos (1 a 600)." }
        if !cost.isEmpty && (costValue == nil || costValue! < 0 || costValue! > 1000) { return "Escribe un costo válido." }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                BusinessScreenHeader(eyebrow: businessName, title: "Paso \(number)")
                field("¿Qué hace el viajero?") {
                    TextField("Ej.: cruza el puente y sube 50 m", text: $what, axis: .vertical)
                        .lineLimit(1...3).onChange(of: what) { _, v in if v.count > 80 { what = String(v.prefix(80)) } }
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("¿Cómo?").font(.system(size: 15, weight: .heavy)).foregroundStyle(Color.verde900)
                    FlowLayout(spacing: 8) {
                        ForEach(APIClient.VisitInfo.Step.modes, id: \.0) { key, label in
                            let on = mode == key
                            Button { mode = on ? nil : key } label: {
                                Text(label).buddyFont(13, on ? .bold : .semibold)
                                    .foregroundStyle(on ? Color.white : Color.verde900)
                                    .padding(.horizontal, 13).frame(height: 36)
                                    .background(on ? Color.verde900 : Color.white, in: Capsule())
                                    .overlay(Capsule().strokeBorder(on ? Color.clear : Color.border))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    field("Tiempo") {
                        HStack {
                            TextField("0", text: $minutes).keyboardType(.numberPad)
                            Text("min").buddyFont(13, .semibold).foregroundStyle(Color.inkMuted)
                        }
                    }
                    field("Costo (opcional)") {
                        HStack {
                            Text("S/").buddyFont(13, .semibold).foregroundStyle(Color.inkMuted)
                            TextField("—", text: $cost).keyboardType(.decimalPad)
                        }
                    }
                }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 140)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if let missing, !(what.isEmpty && step == nil) { Text(missing).buddyFont(12).foregroundStyle(Color.inkMuted) }
                Button {
                    let c = costValue.map { ($0 * 100).rounded() / 100 }
                    onSave(.init(title: what.trimmingCharacters(in: .whitespaces), mode: mode, minutes: minutesValue, cost: c))
                    dismiss()
                } label: {
                    Text(step == nil ? "Agregar paso" : "Guardar paso").buddyFont(16, .bold).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 52)
                        .background(missing == nil ? Color.verde900 : Color.verde900.opacity(0.35), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(missing != nil)
            }
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 12)
            .background(Color.white.shadow(.drop(color: .black.opacity(0.06), radius: 8, y: -4)),
                        in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
            .liftsAboveKeyboard()
        }
        .background(Color.lienzo.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .onAppear {
            guard let step else { return }
            what = step.title; mode = step.mode
            minutes = step.minutes.map(String.init) ?? ""
            cost = step.cost.map { $0 == $0.rounded() ? String(Int($0)) : String(format: "%.2f", $0) } ?? ""
        }
    }

    private func field<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.system(size: 15, weight: .heavy)).foregroundStyle(Color.verde900)
            content()
                .buddyFont(15, .semibold).foregroundStyle(Color.verde900)
                .padding(.horizontal, 14).frame(minHeight: 48)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.border))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
