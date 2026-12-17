import SwiftUI
import PhotosUI
import AuthenticationServices
import CoreLocation
import MapKit

/// 4.º tab en modo negocio: Resumen, Productos y Mi negocio.
struct BusinessHomeView: View {
    let business: ProtoBusiness
    @ObservedObject private var otherUnread = OtherAccountsUnread.shared
    /// Mismo menú "⋯" que Yo (Keyla, 20 Nov 2026).
    var onLinkBusiness: () -> Void = {}
    var onSwitchAccount: () -> Void = {}
    var onLogout: () -> Void = {}
    @ObservedObject private var store = AccountStore.shared
    @State private var offersServices = false   // negocio de servicios (Keyla, 29 Nov 2026)
    @State private var section = 1   // 1 Mi negocio (primero) · 0 Productos (Keyla 20 Nov 2026) · 2 Reservas
    @StateObject private var bookings = BusinessBookings()
    @Environment(\.scenePhase) private var scenePhase
    /// Reservas solo para quien ofrece servicios (o ya recibió una): una tienda de café no la necesita.
    private var showsBookings: Bool {
        isLinked && (offersServices || !bookings.items.isEmpty
                     || remote.contains { ($0.presentations ?? []).contains { OfferUnits.isService($0.unit ?? "") } })
    }
    private var tabs: [SegmentedTabs.Option] {
        showsBookings
            ? [.init(id: "1", label: "Mi negocio"), .init(id: "0", label: "Productos"),
               .init(id: "2", label: "Reservas", weight: 1.15, badge: BookingRules.toAnswer(bookings.items))]
            : [.init(id: "1", label: "Mi negocio"), .init(id: "0", label: "Productos y servicios")]
    }
    /// Al cambiar a una cuenta sin Reservas, vuelve a Mi negocio.
    private var shownSection: Int { section == 2 && !showsBookings ? 1 : section }
    @State private var newName = ""
    @State private var newPrice = ""
    @State private var editing: ProtoProduct? = nil
    @State private var editPrice = ""

    private var live: ProtoBusiness { store.businesses.first { $0.id == business.id } ?? business }
    /// Negocio vinculado a fincas (id = farmId uuid): productos reales de Apartalo.
    private var isLinked: Bool { live.isLinkedAccount }
    @State private var remote: [FincasProduct] = []
    @State private var remoteTotal = 0
    /// Ya se sabe cuántos productos hay: antes, el checklist mostraría un paso falso.
    @State private var remoteLoaded = false
    @State private var productToArchive: FincasProduct? = nil
    /// Producto que se está quitando: su tarjeta muestra un indicador (Keyla, 26 Nov 2026).
    @State private var archivingId: String? = nil
    /// Llaves de «Duplicar» por producto: reintentar no crea copias de más (2 Dic 2026).
    struct DuplicateKeys { var product = UUID().uuidString; var createdId: String? = nil; var pres: [String: String] = [:] }
    @State private var duplicateKeys: [String: DuplicateKeys] = [:]
    @State private var remoteHasMore = false
    @State private var remoteLoading = false
    @State private var remoteError: String? = nil
    /// Solo cuando de verdad falta la sesión de Apartalo se ofrece entrar.
    @State private var remoteNeedsLogin = false
    /// "Invitar a mi equipo" (Keyla, 24 Nov 2026).
    @State private var showInvite = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                header
                    .sheet(isPresented: $showInvite) {
                        InviteTeamSheet(farmId: live.id, businessName: live.name)
                            .presentationDetents([.medium, .large])
                    }
                if !isLinked { Color.clear.frame(height: 0).task { await checkApproval() } }  // el chip "En revisión" ya lo dice; se consulta solo (Keyla, 21 Nov 2026)
                SegmentedTabs(options: tabs,
                              selection: Binding(get: { String(shownSection) }, set: { section = Int($0) ?? 1 }))
                // Las dos secciones quedan vivas; solo se oculta la otra. Así cambiar
                // entre Mi negocio y Productos no vuelve a cargar (Keyla, 26 Nov 2026).
                ZStack(alignment: .top) {
                    Group {
                        if isLinked { remoteProducts } else { productsLocked }
                    }
                    .keptAlive(visible: shownSection == 0)
                    BusinessProfileEditor(businessId: business.id, isLinked: isLinked,
                                          hasProducts: isLinked ? shownTotal > 0 : !live.products.isEmpty,
                                          checklistReady: !isLinked || remoteLoaded,
                                          onShowProducts: { withAnimation { section = 0 } })
                        .keptAlive(visible: shownSection == 1)
                    if shownSection == 2 { BusinessBookingsTab(farmId: business.id, store: bookings) }
                }
            }
            .padding(.horizontal, Spacing.edge)
            .padding(.bottom, 140)
        }
        .keyboardDoneBar()
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background(Color.lienzo)
        // Al desplazar, el contenido pasaba bajo la hora y la isla: franja del fondo arriba.
        .statusBarScrim(Color.lienzo)
        // La carga va en un Task propio: si SwiftUI cancela la tarea de la vista
        // (cambio de pestaña o de cuenta), la petición no muere a medias
        // (antes salía "cancelled", Keyla 20 Nov 2026).
        .task(id: business.id) { if isLinked { await Task { await loadRemote(reset: true) }.value } }
        .onReceive(NotificationCenter.default.publisher(for: .fincasProductsChanged)) { note in
            if isLinked, (note.object as? String) == business.id { Task { await loadRemote(reset: true) } }
        }
        .refreshable {
            if isLinked {
                await Task { async let p: Void = loadRemote(reset: true); async let r: Void = bookings.load(farmId: business.id); _ = await (p, r) }.value
            }
        }
        // Reservas: al entrar, al volver a la app y cuando llega un aviso con la app abierta.
        .task(id: "\(business.id)|\(scenePhase == .active)") {
            if isLinked, scenePhase == .active { await Task { await bookings.load(farmId: business.id) }.value }
        }
        .onReceive(NotificationCenter.default.publisher(for: .pushReceivedForeground)) { _ in
            if isLinked { Task { await bookings.load(farmId: business.id) } }
        }
        .alert("Cambiar precio", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Precio", text: $editPrice).decimalInput($editPrice)
            Button("Guardar") {
                if var p = editing, let v = Double(editPrice.replacingOccurrences(of: ",", with: ".")) {
                    p.price = v; replace(p)
                }
                editing = nil
            }
            Button("Cancelar", role: .cancel) { editing = nil }
        }
    }

    /// Antes de la aprobación no se pueden añadir productos (Keyla, 20 Nov 2026).
    private var productsLocked: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock").foregroundStyle(Color.brand)
                .frame(width: 34, height: 34).background(Color.paleSage, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text("Productos disponibles al aprobar tu negocio").font(BT.headline).foregroundStyle(Color.ink)
                Text("Estamos revisando tu negocio. Entra a Cambiar de cuenta para ver si ya está aprobado. Mientras, completa tu perfil en Mi negocio.")
                    .font(BT.footnote).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
        .cardShadow()
    }

    @State private var checkingApproval = false
    @State private var approvalNote: String? = nil

    /// Solicitud en revisión: se puede consultar si ya fue aprobada.
    private var pendingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "hourglass").foregroundStyle(Color.brand)
                    .frame(width: 34, height: 34).background(Color.paleSage, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text("En revisión").font(BT.headline).foregroundStyle(Color.ink)
                    Text("Revisamos tu negocio y te avisamos. Mientras, puedes completar tu perfil.")
                        .font(BT.footnote).foregroundStyle(Color.inkMuted)
                }
            }
            if let approvalNote { Text(approvalNote).font(BT.footnote).foregroundStyle(Color.inkMuted) }
            Button { Task { await checkApproval() } } label: {
                HStack(spacing: 8) {
                    if checkingApproval { ProgressView().tint(Color.brand) }
                    Text("Revisar estado").font(BT.footnoteBold).foregroundStyle(Color.brand)
                }
                .frame(maxWidth: .infinity).frame(height: 44).background(Color.sageTint, in: Capsule())
            }
            .disabled(checkingApproval)
        }
        .padding(14)
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
        .cardShadow()
    }

    private func checkApproval() async {
        checkingApproval = true
        defer { checkingApproval = false }
        approvalNote = nil
        do {
            let token = try await FincasAuth.validIdToken()
            let answer = try await FincasAuth.session(idToken: token)
            let match = (answer.businesses ?? []).first {
                $0.name.compare(live.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame && $0.farmId != nil
            }
            guard let match, let farmId = match.farmId else {
                approvalNote = "Aún está en revisión."
                return
            }
            _ = try await APIClient.shared.linkFincasBusinesses(firebaseToken: token)
            let st = AccountStore.shared
            let oldId = live.id, reviewCategory = live.category
            var approved = live
            approved.id = farmId
            approved.pending = nil
            approved.category = "Cuenta negocio"
            st.businesses.removeAll { $0.id == oldId || $0.id == farmId }
            st.businesses.append(approved)
            st.activeBusinessId = farmId
            await BusinessHomeView.handOffApproved(oldId: oldId, farmId: farmId, category: reviewCategory)
            Haptic.success()
        } catch {
            approvalNote = "No pudimos revisar ahora. Intenta de nuevo."
        }
    }

    /// Lo que el dueño dejó en el teléfono mientras estaba «En revisión» pasa al negocio
    /// aprobado: fotos (se suben al guardar la ubicación) y categoría (a la base), sin
    /// tablas temporales (Keyla, 4 Dec 2026). Lo usan los dos caminos de aprobación.
    @MainActor
    static func handOffApproved(oldId: String, farmId: String, category: String?) async {
        PendingOwnerPhotos.shared.move(from: oldId, to: farmId)
        // Ubicaciones guardadas en el teléfono: se crean en el servidor (las fotos se suben a la primera).
        await AccountStore.shared.pushLocalLocations(businessId: farmId)
        await saveReviewCategory(category, farmId: farmId)
    }

    /// Pasa la categoría guardada en el teléfono a la base, solo si el negocio aún no tiene una.
    /// Si falla, el dueño puede elegirla después en «Descripción y categoría».
    static func saveReviewCategory(_ name: String?, farmId: String) async {
        guard let name, !name.isEmpty, name != "Cuenta negocio" else { return }
        do {
            let farm = try await APIClient.shared.fetchFarmCategories(farmId: farmId)
            guard farm.main == nil else { return }
            let cats = try await APIClient.shared.fetchSpotCategories()
            guard let id = BusinessRequestLogic.categoryId(for: name, in: cats) else {
                dlog("🏪 [Categorías] «\(name)» no está en el catálogo"); return
            }
            try await APIClient.shared.setFarmCategories(farmId: farmId, main: id, secondary: [])
        } catch {
            dlog("🏪 [Categorías] no se pudo guardar al aprobar: \(error)")
        }
    }

    @ObservedObject private var ownerPhotos = OwnerPhotoStore.shared
    @State private var headerCategoryName: String? = nil
    @State private var headerCity: String? = nil
    @ObservedObject private var coverage = CoverageStore.shared

    /// Sin local físico: las ciudades donde atiende («Villa Rica, Oxapampa»);
    /// con local, la ciudad del lugar (Keyla, 2 Dic 2026).
    private var headerPlaceText: String? {
        if let loc = mainLocation, loc.noPlace == true, let spot = loc.spotId {
            let c = coverage.list(spot).compactMap(\.name).filter { !$0.isEmpty }
            // Espacio que no corta: «Villa Rica» no se parte entre dos líneas.
            if !c.isEmpty { return c.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }.joined(separator: ", ") }
        }
        return headerCity
    }
    @State private var headerFeedCover: String? = nil

    private var mainLocation: BusinessLocation? {
        let locs = live.locations ?? []
        return locs.first(where: \.isMain) ?? locs.first
    }

    private var headerCover: String? {
        mainLocation?.spotId.flatMap { ownerPhotos.cover($0) } ?? headerFeedCover
    }

    /// Tablero «Negocio · Panel de mi negocio» (versión del 2 Dic 2026): el
    /// mismo encabezado que «Tu perfil» — «Tu negocio ⌄» abre Cambiar de cuenta,
    /// el engranaje abre Ajustes — y la misma identidad: foto con aro, nombre,
    /// categoría · ciudad, estado y «Editar».
    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                NavigationLink(value: AccountsRoute()) {
                    HStack(spacing: 6) {
                        Text("Tu negocio")
                            .buddyFont(32, .heavy).tracking(-0.8)
                            .foregroundStyle(Color.verde900)
                            .accessibilityAddTraits(.isHeader)
                        Image(systemName: "chevron.down")
                            .buddyFont(18, .bold)
                            .foregroundStyle(Color.verde900)
                        if otherUnread.count > 0 { UnreadBadge(count: otherUnread.count) }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Cambiar de cuenta")
                Spacer()
                NavigationLink(value: YoSettingsRoute()) {
                    Image(systemName: "gearshape")
                        .buddyFont(19, .medium)
                        .foregroundStyle(Color.verde900)
                        .frame(width: 44, height: 44)
                        .background(Color.white, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ajustes")
            }
            .padding(.top, Spacing.md)

            HStack(spacing: 16) {
                Color.paleSage
                    .overlay {
                        if let c = headerCover {
                            CachedImage(urlString: c) { img in img.resizable().scaledToFill() }
                        } else {
                            Image(systemName: "storefront").buddyFont(30, .medium).foregroundStyle(Color.verde900)
                        }
                    }
                    .frame(width: 96, height: 96).clipShape(Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(live.name).buddyFont(24, .heavy).tracking(-0.5)
                        .foregroundStyle(Color.verde900).lineLimit(1).minimumScaleFactor(0.7)
                    let sub = [isLinked ? headerCategoryName : live.category, headerPlaceText].compactMap { $0 }.joined(separator: " · ")
                    if !sub.isEmpty { Text(sub).buddyFont(13).foregroundStyle(Color.inkMuted).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
                    HStack(spacing: 6) {
                        statusChip
                        if isLinked {
                            NavigationLink(value: BusinessSectionRoute(businessId: live.id, section: .descripcion)) {
                                HStack(spacing: 5) {
                                    Image(systemName: "pencil").buddyFont(11, .bold)
                                    Text("Editar")
                                }
                                .buddyFont(13, .bold).foregroundStyle(Color.verde900)
                                .padding(.horizontal, 11).frame(height: 28)
                                .background(Color.white, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Editar descripción y categoría")
                        }
                    }
                    .padding(.top, 2)
                }
                Spacer(minLength: 0)
            }
        }
        // Ubicaciones nuevas esperan aprobación: "En revisión" hasta que se aprueben (Keyla, 26 Nov 2026).
        // Reintento: si al aprobarse no hubo señal, las ubicaciones del teléfono se suben al abrir.
        .task { if isLinked { await AccountStore.shared.pushLocalLocations(businessId: live.id) } }
        .task(id: (live.locations ?? []).compactMap(\.spotId).joined()) { await loadPendingSpots(); await loadHeaderPlace() }
    }

    /// «Visible» en verde con su punto; si no, el estado real (sin inventar).
    private var statusChip: some View {
        let status = isLinked ? inicioStatus : "En revisión"
        let visible = status == "Visible en Inicio"
        let green = Color(red: 0x1F/255, green: 0x6A/255, blue: 0x41/255)
        return HStack(spacing: 6) {
            Circle().fill(visible ? Color(red: 0x2F/255, green: 0x7A/255, blue: 0x4F/255) : Color.terracota600).frame(width: 7, height: 7)
            Text(visible ? "Visible" : status)
        }
        .buddyFont(13, .bold)
        .foregroundStyle(visible ? green : Color.terracota600)
        .padding(.horizontal, 11).frame(height: 28)
        .background(visible ? Color(red: 0xE3/255, green: 0xF0/255, blue: 0xE6/255) : Color(red: 0xFB/255, green: 0xE7/255, blue: 0xDA/255), in: Capsule())
        .accessibilityLabel(visible ? "Visible en Inicio" : status)
    }

    /// La ficha que ve el viajero: la misma de Inicio (reusar componentes).
    private var travelerCard: APIPlaceCard? {
        guard let loc = mainLocation, let spotId = loc.spotId else { return nil }
        var c = APIPlaceCard(id: spotId, name: loc.name, destinationId: nil, destinationName: headerCity,
                             lat: loc.lat, lng: loc.lng, distanceMeters: nil, coverUrl: headerCover, coverUrls: nil,
                             coverPhotos: nil, coverAuthorName: nil, coverAuthorAvatarUrl: nil,
                             category: headerCategoryName, photoCount: 0, isNew: false, buddyCount: 0, buddies: [])
        if loc.noPlace == true { c.noPlace = true; c.delivers = true }
        return c
    }

    private func loadHeaderPlace() async {
        if isLinked, headerCategoryName == nil,
           let farm = try? await APIClient.shared.fetchFarmCategories(farmId: live.id), let main = farm.main,
           let cats = try? await APIClient.shared.fetchSpotCategories() {
            headerCategoryName = cats.first { $0.id == main }?.name
        }
        guard let loc = mainLocation, let spotId = loc.spotId else { return }
        if loc.noPlace == true { await coverage.load(spotId) }
        await ownerPhotos.load(spotId)
        if let found = try? await APIClient.shared.searchCuratedSpots(query: loc.name),
           let hit = found.first(where: { $0.id == spotId }) {
            headerCity = hit.destination?.name
        }
        if ownerPhotos.cover(spotId) == nil,
           let g = try? await APIClient.shared.fetchSpotGallery(spotId: spotId, limit: 1) {
            headerFeedCover = g.visits.first?.coverPhoto
        }
    }

    @State private var pendingSpotIds: Set<String> = []
    /// nil = aún no se sabe; false = el negocio no tiene categoría (no sale en Inicio).
    @State private var headerHasCategory: Bool? = nil

    /// Estado del negocio en Inicio: sin ubicación, todas en revisión, o visible.
    private var inicioStatus: String {
        let locs = live.locations ?? []
        if locs.isEmpty || headerHasCategory == false { return "No visible en Inicio" }
        let ids = locs.compactMap(\.spotId)
        if !ids.isEmpty && ids.allSatisfy({ pendingSpotIds.contains($0) }) { return "En revisión" }
        return "Visible en Inicio"
    }

    private func loadPendingSpots() async {
        var pending: Set<String> = []
        for loc in live.locations ?? [] {
            guard let id = loc.spotId,
                  let near = try? await APIClient.shared.fetchNearbySpots(lat: loc.lat, lng: loc.lng, radius: 50),
                  let hit = near.first(where: { $0.id == id }) else { continue }
            if hit.isPendingApproval { pending.insert(id) }
        }
        pendingSpotIds = pending
        if isLinked, let cats = try? await APIClient.shared.fetchFarmCategories(farmId: live.id) {
            headerHasCategory = cats.main != nil
        }
    }

    private var resumen: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SectionTitle(title: "Esta semana")
            if isLinked {
                // Sin datos inventados: las visitas llegan cuando el negocio esté en el mapa.
                Text("Las visitas y los productos vistos aparecerán cuando tu negocio esté en el mapa de Buddy.")
                    .font(BT.footnote).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 12) {
                    stat("0", "visitas")
                    stat("0", "productos vistos")
                }
            }
            SectionTitle(title: "Te falta")
            VStack(alignment: .leading, spacing: 10) {
                check("Agregar productos", done: isLinked ? shownTotal > 0 : !live.products.isEmpty)
                check("Agregar contacto", done: !live.contact.isEmpty)
                check("Agregar fotos y horario", done: false)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surface)
            .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
            .cardShadow()
        }
    }

    private func stat(_ n: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(n).font(.system(.title).weight(.bold)).foregroundStyle(Color.brand)
            Text(label).font(BT.footnote).foregroundStyle(Color.inkMuted)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
        .cardShadow()
    }

    private func check(_ t: String, done: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? Color.brand : Color.border)
            Text(t).font(BT.callout).foregroundStyle(done ? Color.inkMuted : Color.ink)
                .strikethrough(done)
        }
    }

    private var productos: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SectionTitle(title: "Productos", count: live.products.count)
            // Alta rápida
            HStack(spacing: 8) {
                TextField("Producto", text: $newName)
                    .font(BT.callout).padding(.horizontal, 14).frame(height: 46)
                    .background(Color.surface, in: Capsule()).cardShadow()
                TextField("S/", text: $newPrice)
                    .decimalInput($newPrice)
                    .font(BT.callout).padding(.horizontal, 14).frame(width: 80, height: 46)
                    .background(Color.surface, in: Capsule()).cardShadow()
                Button {
                    guard let v = Double(newPrice.replacingOccurrences(of: ",", with: ".")),
                          !newName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    var b = live
                    b.products.append(ProtoProduct(name: newName, price: v))
                    store.update(b)
                    newName = ""; newPrice = ""; Haptic.success()
                } label: {
                    Image(systemName: "plus").buddyFont(17, .bold)
                        .foregroundStyle(Color.inkInverse)
                        .frame(width: 46, height: 46).background(Color.brand, in: Circle())
                }
                .accessibilityLabel("Añadir producto")
            }
            if live.products.isEmpty {
                Text("Aún no tienes productos. Escribe el nombre y el precio arriba.")
                    .font(BT.footnote).foregroundStyle(Color.inkMuted)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(live.products.enumerated()), id: \.element.id) { i, p in
                        if i > 0 { Divider().overlay(Color.hairline).padding(.leading, 14) }
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).font(BT.headline)
                                    .foregroundStyle(p.soldOut ? Color.inkMuted : Color.ink)
                                Text(p.soldOut ? "Agotado" : "Disponible")
                                    .font(BT.caption1).foregroundStyle(Color.inkMuted)
                            }
                            Spacer()
                            Button {
                                editPrice = String(format: "%.2f", p.price); editing = p
                            } label: {
                                Text(BuddyFormat.price(p.price))
                                    .font(BT.footnoteBold).foregroundStyle(Color.brand)
                                    .padding(.horizontal, 12).frame(height: 34)
                                    .background(Color.sageTint, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            Toggle("", isOn: Binding(get: { !p.soldOut },
                                                     set: { var q = p; q.soldOut = !$0; replace(q) }))
                                .labelsHidden().tint(Color.brand)
                        }
                        .padding(14)
                    }
                }
                .background(Color.surface)
                .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
                .cardShadow()
                Text("Toca el precio para cambiarlo. El interruptor marca Disponible o Agotado.")
                    .font(BT.caption1).foregroundStyle(Color.inkMuted)
            }
        }
    }

    // MARK: Productos reales (fincas)

    private var remoteProducts: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Encabezado de la pestaña (tablero «Productos · 1. Lista de productos», 2 Dic 2026):
            // título con su número y una línea de para qué sirve.
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    // Tablero «Productos y servicios · Lista» (2 Dic 2026).
                    Text("Productos y servicios")
                        .buddyFont(26, .heavy).tracking(-0.6).foregroundStyle(Color.verde900)
                        .accessibilityAddTraits(.isHeader)
                    if shownTotal > 0 {
                        Text("\(shownTotal)").buddyFont(13, .bold).foregroundStyle(Color.verde900)
                            .padding(.horizontal, 9).frame(height: 24)
                            .background(Color.paleSage, in: Capsule())
                    }
                }
                Text("Lo que vendes y las experiencias que ofreces. Los viajeros te los piden por chat.")
                    .buddyFont(13).foregroundStyle(Color.inkMuted)
            }
            .padding(.top, 4)
            NavigationLink(value: FincasProductRoute(farmId: business.id, product: nil)) {
                HStack(spacing: 8) {
                    Image(systemName: "plus").buddyFont(17, .bold)
                    Text("Agregar producto o servicio").buddyFont(16, .bold)
                }
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity).frame(height: 52)
                .background(Color.verde900, in: Capsule())
            }
            .buttonStyle(.pressable)
            if remoteLoading && remote.isEmpty {
                // Esqueleto con la forma de las tarjetas de producto (Keyla, 3 Dic 2026).
                VStack(alignment: .leading, spacing: 16) {
                    SkeletonBox(cornerRadius: 4).frame(width: 110, height: 11)
                    ForEach(0..<3, id: \.self) { i in
                        HStack(spacing: 12) {
                            SkeletonBox(cornerRadius: 16).frame(width: 64, height: 64)
                            VStack(alignment: .leading, spacing: 8) {
                                SkeletonBox(cornerRadius: 4).frame(width: CGFloat([160, 130, 180][i]), height: 14)
                                SkeletonBox(cornerRadius: 4).frame(width: 90, height: 12)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Cargando tus productos")
            } else if let remoteError, remote.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(remoteError).font(BT.footnote).foregroundStyle(Color.ink)
                    HStack(spacing: 8) {
                        if remoteNeedsLogin {
                        Button { onLinkBusiness() } label: {
                            Text("Volver a entrar").font(BT.footnoteBold).foregroundStyle(Color.inkInverse)
                                .padding(.horizontal, 16).frame(height: 40)
                                .background(Color.brand, in: Capsule())
                        }
                        }
                        Button { Task { await loadRemote(reset: true) } } label: {
                            Text("Reintentar").font(BT.footnoteBold).foregroundStyle(Color.brand)
                                .padding(.horizontal, 16).frame(height: 40)
                                .background(Color.sageTint, in: Capsule())
                        }
                    }
                }
            } else if shownRemote.isEmpty && !remoteHasMore {
                Text("Aún no tienes productos ni servicios.").font(BT.footnote).foregroundStyle(Color.inkMuted)
            } else {
                if let remoteError {
                    Text(remoteError).font(BT.footnote).foregroundStyle(Color.errorRed)
                }
                // Dos grupos: productos y servicios. Un servicio es el que cobra «por persona»,
                // «por noche»… (OfferUnits.isService), igual que en el resto de la app (2 Dic 2026).
                // Los eliminados no se muestran (Keyla, 2 Dic 2026).
                let services = shownRemote.filter(Self.isServiceOffer)
                let goods = shownRemote.filter { !Self.isServiceOffer($0) }
                VStack(alignment: .leading, spacing: 16) {
                    if !goods.isEmpty {
                        ProductEyebrow(text: "Productos · \(goods.count)").padding(.bottom, -6)
                        ForEach(goods) { p in
                            remoteCard(p)
                            .opacity(archivingId == p.id ? 0.5 : 1)
                            .overlay { if archivingId == p.id { ProgressView().tint(Color.brand) } }
                            .allowsHitTesting(archivingId != p.id)
                        }
                    }
                    if !services.isEmpty {
                        ProductEyebrow(text: "Servicios · \(services.count)").padding(.bottom, -6).padding(.top, goods.isEmpty ? 0 : 8)
                        ForEach(services) { p in
                            serviceCard(p)
                            .opacity(archivingId == p.id ? 0.5 : 1)
                            .overlay { if archivingId == p.id { ProgressView().tint(Color.brand) } }
                            .allowsHitTesting(archivingId != p.id)
                        }
                    }
                    if remoteHasMore {
                        ProgressView().tint(Color.brand).frame(maxWidth: .infinity).frame(height: 44)
                            // .task y no onAppear+Task: se cancela si la fila sale de pantalla; loadRemote ya evita pedir dos veces.
                            .task { await loadRemote(reset: false) }
                    }
                }
                Text("Toca uno para editarlo. Usa ⋯ para ocultarlo, duplicarlo o eliminarlo.")
                    .buddyFont(12).foregroundStyle(Color.inkMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
        }
        .task(id: business.id) { offersServices = await OfferUnits.businessIsService(business.id) }
        // Eliminar = archivar en el servidor; pide confirmación (tablero «Productos · 1», 2 Dic 2026).
        // Alerta centrada con el nombre (2 Dic 2026): el diálogo anterior salía como
        // globo apuntando al primer producto de la lista y parecía borrar otro.
        .alert(productToArchive.map(Self.isServiceOffer) == true ? "¿Eliminar este servicio?" : "¿Eliminar este producto?", isPresented: Binding(get: { productToArchive != nil }, set: { if !$0 { productToArchive = nil } })) {
            Button("Cancelar", role: .cancel) { productToArchive = nil }
            Button("Eliminar", role: .destructive) {
                if let p = productToArchive { Task { await archive(p) } }
                productToArchive = nil
            }
        } message: { Text("«\(productToArchive?.name ?? "")» deja de verse en tu ficha.") }
    }

    private func archive(_ p: FincasProduct) async {
        archivingId = p.id
        defer { archivingId = nil }
        do {
            try await FincasAuth.archiveProduct(farmId: business.id, productId: p.id)
            Haptic.success()
            refreshInicioAfterOwnerChange("producto")
            await loadRemote(reset: true)
        } catch {
            remoteError = error.localizedDescription
        }
    }

    /// Interruptor «Visible» y «Ocultar»: activo = se ve, borrador = guardado pero nadie lo ve
    /// (tablero «Productos · 1. Lista de productos», 2 Dic 2026).
    private func setVisible(_ p: FincasProduct, _ on: Bool) async {
        archivingId = p.id
        defer { archivingId = nil }
        remoteError = nil
        do {
            try await FincasAuth.updateProduct(farmId: business.id, productId: p.id, fields: ["status": on ? "active" : "draft"])
            Haptic.success()
            refreshInicioAfterOwnerChange("producto")
            await loadRemote(reset: true)
        } catch {
            remoteError = error.localizedDescription
        }
    }

    /// «Duplicar»: una copia oculta (borrador) con las mismas presentaciones. Las llaves se
    /// guardan por producto: si falla y se reintenta, no se crean copias de más (2 Dic 2026).
    private func duplicate(_ p: FincasProduct) async {
        var keys = duplicateKeys[p.id] ?? DuplicateKeys()
        duplicateKeys[p.id] = keys
        archivingId = p.id
        defer { archivingId = nil }
        remoteError = nil
        do {
            let farm = business.id
            let newId: String
            if let id = keys.createdId { newId = id } else {
                newId = try await FincasAuth.createProduct(farmId: farm, name: "\(p.name) (copia)",
                                                           description: p.description ?? "", key: keys.product)
                keys.createdId = newId
                duplicateKeys[p.id] = keys
            }
            for pr in p.presentations ?? [] {
                var fields: [String: Any] = ["packSize": pr.packSize ?? 1, "unit": pr.unit ?? "unidad",
                                             "price": pr.price ?? 0, "visible": pr.visible ?? true]
                let k = keys.pres[pr.id] ?? UUID().uuidString
                keys.pres[pr.id] = k
                duplicateKeys[p.id] = keys
                try await FincasAuth.createPresentation(farmId: farm, productId: newId, fields: fields, key: k)
            }
            duplicateKeys[p.id] = nil
            Haptic.success()
            await loadRemote(reset: true)
        } catch {
            remoteError = error.localizedDescription
        }
    }

    static func isServiceOffer(_ p: FincasProduct) -> Bool {
        let pres = p.presentations ?? []
        return !pres.isEmpty && pres.allSatisfy { OfferUnits.isService($0.unit ?? "") }
    }

    /// Menú ⋯ de una tarjeta: Ocultar/Mostrar, Duplicar, Eliminar.
    private func offerMenu(_ p: FincasProduct) -> some View {
        let visible = p.status == "active"
        return Menu {
            if visible {
                Button { Task { await setVisible(p, false) } } label: { Label("Ocultar", systemImage: "eye.slash") }
            } else {
                Button { Task { await setVisible(p, true) } } label: { Label("Mostrar", systemImage: "eye") }
            }
            Button { Task { await duplicate(p) } } label: { Label("Duplicar", systemImage: "plus.square.on.square") }
            Button(role: .destructive) { productToArchive = p } label: { Label("Eliminar", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis").buddyFont(16, .bold).foregroundStyle(Color.verde900)
                .frame(width: 36, height: 36)
                .background(Color.lienzo, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Opciones de \(p.name)")
    }

    private func visibleSwitch(_ p: FincasProduct) -> some View {
        Toggle(isOn: Binding(get: { p.status == "active" }, set: { on in Task { await setVisible(p, on) } })) {
            Text("Visible").buddyFont(13, .semibold).foregroundStyle(Color.inkMuted)
        }
        .tint(Color.success)
        .fixedSize()
        .accessibilityLabel("Mostrar \(p.name) en tu ficha")
    }

    /// Tarjeta de servicio (tablero «Productos y servicios · Lista», 2 Dic 2026): solo lo que
    /// hoy se guarda (foto, nombre, precio con su unidad, visible). Duración, grupo, horarios y
    /// solicitudes esperan el plan de reservas (docs/plan-reservas-servicios.md).
    private func serviceCard(_ p: FincasProduct) -> some View {
        let pres = p.presentations ?? []
        let visible = p.status == "active"
        let first = pres.first { $0.visible != false } ?? pres.first
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                NavigationLink(value: FincasProductRoute(farmId: business.id, product: p)) {
                    HStack(alignment: .top, spacing: 12) {
                        CachedImage(urlString: p.coverUrl) { img in img.resizable().scaledToFill() } placeholder: {
                            BuddyIcon(name: .eventos, size: 26)
                                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paleSage)
                        }
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .opacity(visible ? 1 : 0.5)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(p.name).buddyFont(17, .heavy).tracking(-0.2)
                                .foregroundStyle(Color.verde900).lineLimit(2).multilineTextAlignment(.leading)
                            HStack(spacing: 6) {
                                Text("Servicio").buddyFont(11, .bold).foregroundStyle(Color.terracota600)
                                    .padding(.horizontal, 8).frame(height: 24)
                                    .background(Color.terracota50, in: Capsule())
                                if !visible {
                                    Text(p.status == "archived" ? "Eliminado" : "Oculto")
                                        .buddyFont(11, .bold).foregroundStyle(Color.inkMuted)
                                        .padding(.horizontal, 8).frame(height: 24)
                                        .background(Color.lienzo, in: Capsule())
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                offerMenu(p)
            }
            if let first {
                HStack {
                    if pres.count > 1 {
                        Text("\(pres.count) opciones").buddyFont(12).foregroundStyle(Color.inkMuted)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 0) {
                        if let price = first.price {
                            Text(BuddyFormat.price(price)).buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                        }
                        Text(first.unit ?? "").buddyFont(11).foregroundStyle(Color.inkMuted)
                    }
                }
                .padding(.top, 10)
                .overlay(alignment: .top) { Rectangle().fill(Color.lineaSuave).frame(height: 1) }
            }
            HStack {
                Spacer(minLength: 0)
                visibleSwitch(p)
            }
        }
        .padding(16)
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: 24))
    }

    private func remoteCard(_ p: FincasProduct) -> some View {
        let photo = p.coverUrl
        let pres = p.presentations ?? []
        let visible = p.status == "active"
        let unitWord = pres.count == 1 ? (false ? "opción" : "presentación")
                                       : (false ? "opciones" : "presentaciones")
        // Tarjeta del tablero «Productos · 1. Lista de productos» (2 Dic 2026): foto, nombre,
        // cuántas presentaciones, menú ⋯; abajo cada presentación, «Otra presentación» y «Visible».
        // Sin categoría ni forma de entrega: el servidor aún no las guarda (docs/apartalo-requisitos-productos.md).
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                NavigationLink(value: FincasProductRoute(farmId: business.id, product: p)) {
                    HStack(alignment: .top, spacing: 12) {
                        CachedImage(urlString: photo) { img in
                            img.resizable().scaledToFill()
                        } placeholder: {
                            BuddyIcon(name: .productos, size: 26)
                                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paleSage)
                        }
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .opacity(visible ? 1 : 0.5)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(p.name).buddyFont(17, .heavy).tracking(-0.2)
                                .foregroundStyle(Color.verde900).lineLimit(2).multilineTextAlignment(.leading)
                            Text("\(pres.count) \(unitWord)")
                                .buddyFont(13).foregroundStyle(Color.inkMuted)
                            if !visible {
                                Text(p.status == "archived" ? "Eliminado" : "Oculto")
                                    .buddyFont(11, .bold).foregroundStyle(Color.inkMuted)
                                    .padding(.horizontal, 8).frame(height: 24)
                                    .background(Color.lienzo, in: Capsule())
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                offerMenu(p)
            }
            if !pres.isEmpty {
                VStack(spacing: 0) {
                    ForEach(pres) { pr in
                        // Tocar una presentación abre su pantalla (Keyla, 26 Nov 2026).
                        NavigationLink(value: FincasProductRoute(farmId: business.id, product: p, focusPresentationId: pr.id)) {
                            ProductPresentationRow(photoUrl: pr.photos?.first?.url ?? pr.photoUrl ?? photo,
                                                   label: pr.label.isEmpty ? "Presentación" : pr.label,
                                                   price: pr.price, hidden: pr.visible == false)
                        }
                        .buttonStyle(.pressable)
                        .overlay(alignment: .top) { Rectangle().fill(Color.lineaSuave).frame(height: 1) }
                    }
                }
            }
            HStack(spacing: 10) {
                NavigationLink(value: FincasProductRoute(farmId: business.id, product: p, addPresentation: true)) {
                    HStack(spacing: 6) {
                        Image(systemName: "plus").buddyFont(15, .bold)
                        Text(false ? "Otra opción" : "Otra presentación").buddyFont(13, .bold)
                    }
                    .foregroundStyle(Color.verde900)
                    .padding(.horizontal, 14).frame(height: 38)
                    .background(Color.paleSage, in: Capsule())
                }
                .buttonStyle(.pressable)
                Spacer(minLength: 0)
                Toggle(isOn: Binding(get: { visible }, set: { on in Task { await setVisible(p, on) } })) {
                    Text("Visible").buddyFont(13, .semibold).foregroundStyle(Color.inkMuted)
                }
                .tint(Color.success)
                .fixedSize()
                .accessibilityLabel("Mostrar \(p.name) en tu ficha")
            }
            // Aviso para completar la ficha: solo lo que el servidor guarda (la descripción).
            if (p.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                NavigationLink(value: FincasProductRoute(farmId: business.id, product: p)) {
                    HStack(spacing: 8) {
                        Image(systemName: "pencil").buddyFont(14, .semibold)
                        Text("Agrega una descripción").buddyFont(13, .semibold)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right").buddyFont(13, .semibold).foregroundStyle(Color.inkMuted)
                    }
                    .foregroundStyle(Color.terracota600)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(Color.terracota50, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.pressable)
            }
        }
        .padding(16)
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: 24))
    }

    /// Sin los eliminados; `remote` sigue completo para paginar con su offset.
    private var shownRemote: [FincasProduct] { remote.filter { $0.status != "archived" } }
    private var shownTotal: Int { max(0, remoteTotal - (remote.count - shownRemote.count)) }

    private func loadRemote(reset: Bool) async {
        if remoteLoading { return }
        remoteLoading = true
        defer { remoteLoading = false }
        do {
            let page = try await FincasAuth.products(farmId: business.id, offset: reset ? 0 : remote.count)
            let fresh = page.items.filter { n in !remote.contains { $0.id == n.id } }
            remote = reset ? page.items : remote + fresh
            // Fotos subidas desde otra app: la lista del dueño a veces no las trae.
            if remote.contains(where: { $0.coverUrl == nil }) {
                let farm = business.id
                let pub = (try? await FincasAuth.publicProducts(farmId: farm)) ?? []
                let covers = Dictionary(pub.compactMap { p in p.coverUrl.map { (p.id, $0) } }, uniquingKeysWith: { a, _ in a })
                remote = remote.map { p in
                    guard p.coverUrl == nil, let u = covers[p.id] else { return p }
                    var q = p; q.photoUrl = u; return q
                }
            }
            remoteTotal = page.total ?? remote.count
            remoteLoaded = true
            remoteHasMore = (page.hasMore ?? false) && !(reset ? page.items.isEmpty : fresh.isEmpty)
            remoteError = nil
            remoteNeedsLogin = false
        } catch is CancellationError {
            // cancelada: no es un error para mostrar
        } catch let e as URLError where e.code == .cancelled {
            // cancelada: no es un error para mostrar
        } catch FincasAuth.FincasError.signIn(let m) {
            remoteError = m
            remoteNeedsLogin = true
        } catch {
            remoteError = error.localizedDescription
            remoteNeedsLogin = false
        }
    }

    private var miNegocio: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            // Texto propio: SectionTitle pasa todo a minúscula y "Buddy" es un nombre.
            Text("Tu página en Buddy")
                .font(.system(.title3).weight(.bold))
                .foregroundStyle(Color.brand)
            VStack(alignment: .leading, spacing: 10) {
                info("Nombre", live.name)
                info("Categoría", isLinked ? "Por elegir" : live.category)
                info("Contacto", live.contact.isEmpty ? "Por completar" : live.contact)
                info("Estado", isLinked ? "Vinculado" : "En revisión")
            }
            .padding(14)
            .background(Color.surface)
            .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
            .cardShadow()
            Text("Próximamente: fotos, horario, ubicación, \"Ver como visitante\" y tu QR para imprimir.")
                .font(BT.caption1).foregroundStyle(Color.inkMuted)
        }
    }

    private func info(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(BT.footnote).foregroundStyle(Color.inkMuted)
            Spacer()
            Text(v).font(BT.footnoteBold).foregroundStyle(Color.ink)
        }
    }

    private func replace(_ p: ProtoProduct) {
        var b = live
        if let i = b.products.firstIndex(where: { $0.id == p.id }) { b.products[i] = p; store.update(b) }
    }
}


extension View {
    /// Pinta el área de la barra de estado con el fondo de la pantalla, para que el
    /// contenido que se desplaza no quede bajo la hora ni la isla (Keyla, 2 Dic 2026).
    func statusBarScrim(_ color: Color) -> some View {
        overlay(alignment: .top) {
            GeometryReader { g in
                color.frame(height: g.safeAreaInsets.top).ignoresSafeArea(edges: .top)
            }
            .frame(height: 0)
            .allowsHitTesting(false)
        }
    }
}
