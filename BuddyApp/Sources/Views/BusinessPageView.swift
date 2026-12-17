import SwiftUI
import MapKit

// MARK: - Ficha del negocio · Pantalla completa (Keyla, 2 Dic 2026)
// Tablero «Ficha del negocio · Pantalla completa (desde el mapa o una lista)». Página
// normal, sin mapa detrás (como TouristPlaceView y ProductDetailView). Reúsa la galería
// del detalle de producto y los datos que ya cargaba el panel del negocio
// (PlaceGuideDetailSheet). Una sección solo se ve si hay datos.

struct BusinessPageView: View {
    let card: APIPlaceCard
    /// Dueño viendo SU negocio (Negocio › Ver mi negocio / Ubicación): el lápiz abre
    /// el panel de edición de siempre.
    var ownerRoute: BusinessPlaceRoute? = nil

    /// Volver propio (abierta encima de Buscar): sale deslizando como esas pantallas.
    var onBack: (() -> Void)? = nil
    @Environment(\.dismiss) private var systemDismiss
    private func dismiss() { if let onBack { onBack() } else { systemDismiss() } }
    @Environment(\.businessEdit) private var businessEdit
    @ObservedObject private var infoStore = SpotInfoStore.shared
    @ObservedObject private var ownerStore = OwnerPhotoStore.shared
    @State private var products: [FincasProduct] = []
    /// El negocio está vinculado (tiene a quién escribir), como «Escribir» en el panel.
    @State private var linked = false
    @State private var gallery: APIPlaceGallery?
    @State private var photoIndex = 0
    @State private var viewer: PhotoSet?
    @State private var photoFrames = PhotoFrames()
    @State private var fullGallery: GalleryRoute?
    @State private var community: PlaceCommunityRoute?
    /// Publicaciones de viajeros con fotos (lo que lista «Ver N»).
    private var communityCount: Int { (gallery?.visits ?? []).filter { $0.coverPhoto != nil }.count }
    @State private var chatTarget: BusinessChatTarget?
    @State private var productRoute: ProductDetailRoute?
    @State private var allProducts: BusinessProductsRoute?
    @State private var editing: BusinessPlaceRoute?
    @State private var showMap = false
    @State private var sharing: ShareTarget?
    @State private var showTransport = false
    @ObservedObject private var spotsStore = SpotsStore.shared
    /// Negocios de transporte de la zona: la fila «¿Necesitas transporte?» abre su lista.
    private var transportPlaces: [APIPlaceCard] {
        spotsStore.spots.filter {
            ($0.category ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains("transport")
        }
    }
    @State private var photoGone = false
    /// Datos de la visita cuando el negocio también es lugar turístico.
    @State private var touristVisit: APIClient.VisitInfo?
    /// La ficha se muestra completa de una vez: mientras carga, solo el loader (Keyla, 3 Dic 2026).
    @State private var ready = false

    struct PhotoSet: Identifiable { let id = UUID(); let photos: [String]; let start: Int; var zoom: String = "g" }
    struct GalleryRoute: Identifiable { let id = UUID(); let photos: [String] }

    private var spotId: String { card.id.lowercased() }
    private var info: APIClient.SpotInfo? { infoStore.info[spotId] }
    private var isOwner: Bool {
        if let e = businessEdit, e.spotId.lowercased() == spotId { return true }
        return ownerRoute != nil
    }
    private var hasLocation: Bool { card.noPlace != true && card.lat != nil && card.lng != nil }
    private var ownerUrls: [String] { ownerStore.photos(spotId).map(\.url) }
    private var travelerPhotos: [String] {
        var out: [String] = []
        for u in gallery?.visits.flatMap(\.photos) ?? [] where !u.isEmpty && !ownerUrls.contains(u) && !out.contains(u) { out.append(u) }
        return out
    }
    /// Arriba solo las fotos del negocio (Keyla, 4 Dic 2026): las de viajeros van en su
    /// sección, y así el panel («1 de 3 fotos») coincide con lo que ve el visitante.
    /// Sin fotos del negocio, la portada de la tarjeta o las de viajeros para no dejarla vacía.
    private var heroPhotos: [String] {
        if !ownerUrls.isEmpty { return ownerUrls }
        var out: [String] = []
        for u in [card.coverUrl].compactMap({ $0 }) + (card.coverUrls ?? []) where !u.isEmpty && !out.contains(u) { out.append(u) }
        return out.isEmpty ? travelerPhotos : out
    }
    private var allPhotos: [String] {
        var out = ownerUrls
        for u in travelerPhotos where !out.contains(u) { out.append(u) }
        return out
    }
    private var gray: Color { Color(red: 0xED/255, green: 0xED/255, blue: 0xEA/255) }

    var body: some View {
        ScrollViewReader { _ in
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                galleryView
                VStack(alignment: .leading, spacing: 28) {
                    titleBlock
                    if info?.touristKind != nil, let v = touristVisit {
                        // Tablero «Ficha · Negocio que también es lugar turístico» (Keyla, 3 Dic 2026):
                        // recuadros, sobre el lugar, TU VISITA (cómo llegar, qué llevar,
                        // entrada (Keyla, 3 Dic 2026: después de Qué llevar), horario, para tu visita) y DEL NEGOCIO (productos, fotos, comunidad).
                        TouristFactsGrid(visit: v, entryText: touristEntryText)
                        if let about = info?.about, !about.isEmpty { aboutSection(about) }
                        else if let tags = info?.tags, !tags.isEmpty { FlowLayoutTags(tags: tags) }
                        TouristDivider(text: "TU VISITA")
                        Group {
                            if hasLocation { touristLocationSection(v) }
                            else { TouristHowToGet(visit: v, placeName: readableBusinessName(card.name)) }
                        }
                        TouristBring(visit: v)
                        if let e = info?.entry, e.charges, !e.rates.isEmpty { entrySection(e) }
                        if let h = info?.hours, h.count == 7 { hoursSection(h) }
                        if hasVisitInfo { visitSection }
                        TouristDivider(text: "DEL NEGOCIO")
                        if !products.isEmpty { touristProductsSection }
                        if !ownerUrls.isEmpty { photosSection }
                        communitySection
                    } else {
                    // Entrada (tablero «Ficha del negocio», 3 Dic 2026): solo si el negocio cobra.
                    if let e = info?.entry, e.charges, !e.rates.isEmpty { entrySection(e) }
                    if let about = info?.about, !about.isEmpty { aboutSection(about) }
                    else if let tags = info?.tags, !tags.isEmpty { FlowLayoutTags(tags: tags) }
                    if !products.isEmpty { productsSection }
                    if !ownerUrls.isEmpty { photosSection }
                    if let h = info?.hours, h.count == 7 { hoursSection(h) }
                    if hasVisitInfo { visitSection }
                    // «Ubicación» quitada (Keyla, 3 Dic 2026); en su lugar «Cómo llegar» para cualquier negocio:
                    // los pasos del dueño o, sin pasos, solo el último paso con el mapa pequeño.
                    if hasLocation { touristLocationSection((touristVisit ?? .empty).withoutSignal) }   // señal: solo en Lugar turístico
                    communitySection
                    }
                }
                // Espacio extra al final: la barra fija de abajo no tapa la última fila (fotos de viajeros).
                .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 56)
            }
        }
        .tracksScreen(.place)
        }
        .scrollIndicators(.hidden)
        .ignoresSafeArea(edges: .top)
        // La hora no queda sobre el contenido cuando la foto ya subió (patrón de ProductDetailView).
        .overlay(alignment: .top) {
            Color.lienzo.frame(height: windowTopInset()).offset(y: -windowTopInset())
                .opacity(photoGone ? 1 : 0).animation(.easeInOut(duration: 0.15), value: photoGone)
                .allowsHitTesting(false)
        }
        // Volver, guardar y compartir quedan fijos arriba al desplazar (Keyla, 2 Dic 2026).
        // El esqueleto va debajo de la barra real: el botón volver no se mueve al cargar (Keyla, 4 Dic 2026).
        .overlay { if !ready && PageCache.business[spotId] == nil { PageLoader { dismiss() } } }
        .overlay(alignment: .top) { pinnedTopBar }
        .background(Color.lienzo.ignoresSafeArea())
        // El esqueleto va debajo de la franja de volver deslizando: tapaba el gesto.
        // Ya guardada: nunca se dibuja el esqueleto. Quitarlo al instante durante la
        // animación de entrada dejaba una copia invisible que tapaba el botón volver.
        .edgeSwipeBack { dismiss() }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .task(id: spotId) { await open() }
        .fullScreenCover(isPresented: $showMap) {
            PlaceFocusMapScreen(card: card, onOpenPage: { showMap = false })
        }
        .fullScreenCover(isPresented: $showTransport) {
            TransportListView(placeName: readableBusinessName(card.name), businesses: transportPlaces, visit: touristVisit)
        }
        .onReceive(NotificationCenter.default.publisher(for: .fincasProductsChanged)) { _ in Task { await loadProducts() } }
        .onReceive(NotificationCenter.default.publisher(for: .journeyPublished)) { _ in
            Task { gallery = try? await APIClient.shared.fetchSpotGallery(spotId: spotId) }
        }
        .fullScreenCover(item: Binding(get: { viewer }, set: { v in presentPhotoViewer { viewer = v } })) { v in
            // Igual que todas las fotos (Keyla, 3 Dic 2026): crece desde la foto tocada y,
            // al cerrar (X o deslizar hacia abajo), vuelve a la foto que se está viendo.
            PlacePhotoViewer(photos: v.photos, inicial: v.start,
                             onShowing: { n in if v.zoom == "g" { photoIndex = n } },
                             sourceFrame: { n in v.photos.indices.contains(n) ? photoFrames.source("\(v.zoom)|\(v.photos[n])") : nil },
                             landingChrome: AnyView(pinnedTopBar))
        }
        .sheet(item: $sharing) { CompartirSheet(target: $0) }
        .sheet(item: $fullGallery) { g in PlaceFullGallerySheet(placeName: readableBusinessName(card.name), photos: g.photos) }
        .navigationDestination(item: $chatTarget) { t in BusinessChatView(target: t, pushed: true) }
        .navigationDestination(item: $productRoute) { r in ProductDetailView(route: r) }
        .navigationDestination(item: $community) { r in PlaceCommunityView(route: r) }
        .navigationDestination(item: $allProducts) { r in BusinessProductsScreen(card: r.card) }
        .navigationDestination(item: $editing) { r in BusinessPlaceScreen(route: r, editsInPanel: true) }
    }


    /// Volver, guardar y compartir. El visor de fotos dibuja una copia que aparece al aterrizar la foto.
    private var pinnedTopBar: some View {
            HStack {
                CircleBackButton { dismiss() }
                Spacer()
                HStack(spacing: 10) {
                    if isOwner, let r = ownerEditRoute {
                        Button { editing = r } label: {
                            circle { Image(systemName: "pencil").buddyFont(16, .semibold).foregroundStyle(Color.verde900) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Editar mi negocio")
                    }
                    if Session.isVerified && !isOwner {
                        let saved = info?.savedByMe ?? false
                        Button {
                            Haptic.select(); Task { _ = await infoStore.toggleSaved(spotId) }
                        } label: {
                            circle {
                                Image(systemName: saved ? "bookmark.fill" : "bookmark")
                                    .buddyFont(16, .semibold).foregroundStyle(Color.verde900)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(info == nil)
                        .accessibilityLabel(saved ? "Quitar de guardados" : "Guardar")
                    }
                    Button { sharing = shareTarget } label: { circle { BuddyIcon(name: .compartir, size: 20, duotone: false) } }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Compartir")
                }
            }
            .padding(.horizontal, 16).padding(.top, 4)
        }

    // MARK: Galería (la del detalle de producto)

    private var galleryView: some View {
        let list = heroPhotos
        return ZStack {
            if list.isEmpty {
                CategoryGlyph(category: card.category ?? "", size: 48, color: .verde900)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paleSage)
            } else {
                TabView(selection: $photoIndex) {
                    ForEach(Array(list.enumerated()), id: \.element) { i, u in
                        // Foto entera, con sus proporciones reales, sobre el gris del tablero.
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
        .background(gray)
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 28, bottomTrailingRadius: 28))
        .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 140 } action: { photoGone = $0 }
        .overlay(alignment: .bottomTrailing) {
            if list.count > 1 {
                Text("\(photoIndex + 1) / \(list.count)").buddyFont(12, .bold).foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .padding(14)
                    .accessibilityHidden(true)
            }
        }
    }

    private func circle<L: View>(@ViewBuilder _ label: () -> L) -> some View {
        label().frame(width: 44, height: 44)
            .background(Color.white, in: Circle())
            .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
    }

    /// «Compartir negocio» (canvas «Compartir negocio · 1–4»); con «Lugar turístico» activado, como lugar.
    private var shareTarget: ShareTarget {
        let tourist = info?.touristKind != nil
        let names = products.map(\.name).filter { !$0.isEmpty }
        return ShareTarget(kind: tourist ? .lugar : .negocio, spotId: spotId, name: readableBusinessName(card.name),
                           eyebrow: eyebrow,
                           subtitle: ([card.category] + [names.isEmpty ? nil : names.prefix(2).joined(separator: ", ")])
                               .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") + " · Pide por chat en Buddy",
                           coverUrl: heroPhotos.first, tags: Array(names.prefix(3)),
                           photoCredit: readableBusinessName(card.name))
    }

    /// La ruta del panel de edición: la que trajo Negocio, o una armada con el contexto del dueño.
    private var ownerEditRoute: BusinessPlaceRoute? {
        if let ownerRoute { return ownerRoute }
        guard let e = businessEdit, e.spotId.lowercased() == spotId else { return nil }
        return BusinessPlaceRoute(businessId: e.businessId, locationId: e.locationId, spotId: spotId,
                                  destinationId: card.destinationId, name: card.name,
                                  lat: card.lat ?? 0, lng: card.lng ?? 0, noPlace: !hasLocation)
    }

    // MARK: Título

    private var eyebrow: String {
        // Negocio con «Lugar turístico» activado (Keyla, 3 Dic 2026).
        if let k = info?.touristKind { return "Lugar turístico · \(k)".uppercased() }
        return [card.category, card.destinationName ?? "Villa Rica"].compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: " · ").uppercased()
    }

    /// «Abierto · cierra 8:00 p. m.» o «Cerrado · abre mañana 9:00 a. m.».
    private var openText: (open: Bool, text: String)? {
        guard let h = info?.hours, h.count == 7 else { return nil }
        return (PlacePublicInfo.isOpenNow(h), PlacePublicInfo.nowText(h).replacingOccurrences(of: " ahora", with: ""))
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProductEyebrow(text: eyebrow)
            Text(readableBusinessName(card.name)).buddyFont(28, .heavy).tracking(-0.6).foregroundStyle(Color.verde900)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            statusLine
            // «Lugar privado · te atiende Rosa» (tablero del lugar turístico, 3 Dic 2026).
            if info?.touristKind != nil {
                HStack(spacing: 6) {
                    Image(systemName: "house").font(.system(size: 12, weight: .semibold))
                    Text(attendant?.name.map { "Lugar privado · te atiende \($0)" } ?? "Lugar privado")
                        .buddyFont(12, .bold)
                }
                .foregroundStyle(Color.verde900)
                .padding(.horizontal, 10).frame(height: 28)
                .background(Color(hex: "DDE5DC"), in: Capsule())
                .padding(.top, 4)
            }
            // Sin «Escribir» aquí (Keyla, 3 Dic 2026): está en la barra de abajo.
        }
    }

    @ViewBuilder private var statusLine: some View {
        let dist = HomePlaceCard.realDistance(card).map { $0.hasPrefix("A ") ? String($0.dropFirst(2)) : $0 }
        if dist != nil || openText != nil {
            HStack(spacing: 6) {
                if let dist { Text(dist).foregroundStyle(Color.inkMuted) }
                if dist != nil && openText != nil { Text("·").foregroundStyle(Color.inkMuted) }
                if let o = openText {
                    Circle().fill(o.open ? Color.success : Color.errorRed).frame(width: 7, height: 7)
                    let parts = o.text.components(separatedBy: " · ")
                    (Text(parts.first ?? "").foregroundStyle(o.open ? Color.success : Color.inkMuted).fontWeight(.semibold)
                     + Text(parts.count > 1 ? " · " + parts.dropFirst().joined(separator: " · ") : "").foregroundStyle(Color.inkMuted))
                }
            }
            .buddyFont(14)
            .accessibilityElement(children: .combine)
        }
    }

    private func sectionTitle(_ title: String, eyebrow: String? = nil, link: String? = nil, action: (() -> Void)? = nil) -> some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                if let eyebrow { ProductEyebrow(text: eyebrow) }
                Text(title).buddyFont(20, .heavy).foregroundStyle(Color.verde900)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer()
            if let link, let action {
                Button(action: action) { SeeAllPill(title: link) }.buttonStyle(.pressable)
            }
        }
    }

    private func entrySection(_ e: EntryInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Entrada")
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "ticket").buddyFont(18).foregroundStyle(Color(hex: "A8521F"))
                        .frame(width: 40, height: 40).background(Color(hex: "FBE7DA"), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(e.fromPrice.map { (e.rates.count > 1 ? "Desde " : "") + EntryInfo.money($0) } ?? "Gratis").buddyFont(16, .heavy).foregroundStyle(Color.verde900)
                        Text("Pagas al llegar · no necesitas reservar").buddyFont(12).foregroundStyle(Color.inkMuted)
                    }
                }
                .padding(.bottom, 12)
                ForEach(e.rates) { r in
                    Rectangle().fill(Color(hex: "EFEEE8")).frame(height: 1)
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.name).buddyFont(14, .bold).foregroundStyle(Color.verde900)
                            if let n = r.note, !n.isEmpty { Text(n).buddyFont(12).foregroundStyle(Color.inkMuted) }
                        }
                        Spacer()
                        Text(EntryInfo.money(r.price)).buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                    }
                    .padding(.vertical, 10)
                }
                if !e.includes.isEmpty {
                    Rectangle().fill(Color(hex: "EFEEE8")).frame(height: 1)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Incluye").buddyFont(12, .bold).foregroundStyle(Color.inkMuted)
                        FlowLayout(spacing: 8) {
                            ForEach(e.includes, id: \.self) { t in
                                HStack(spacing: 5) { Image(systemName: "checkmark").buddyFont(11, .heavy); Text(t).buddyFont(13, .bold) }
                                    .foregroundStyle(Color.verde900).padding(.horizontal, 11).frame(height: 30)
                                    .background(Color(hex: "E3ECE4"), in: Capsule())
                            }
                        }
                    }
                    .padding(.top, 10).padding(.bottom, 8)
                }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private func aboutSection(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(info?.touristKind != nil ? "Sobre el lugar" : "Sobre el negocio")
            Text(text).buddyFont(15).foregroundStyle(Color.verde900).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if let tags = info?.tags, !tags.isEmpty { FlowLayoutTags(tags: tags).padding(.top, 2) }
        }
    }

    // MARK: Lugar turístico: productos en fila (tablero «Ficha · Negocio que también es lugar turístico»)

    private var touristProductsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle("Productos y servicios", link: "Ver \(products.count)") { allProducts = BusinessProductsRoute(card: card) }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(products) { p in touristProductCard(p) }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -20)
        }
    }

    private func touristProductCard(_ p: FincasProduct) -> some View {
        let s = shown(p)
        let service = isService(p)
        let prices = s.compactMap(\.price)
        let cover = s.first.flatMap { $0.photos?.first?.url ?? $0.photoUrl } ?? p.coverUrl
        return Button { productRoute = ProductDetailRoute(card: card, product: p, presId: nil) } label: {
            VStack(alignment: .leading, spacing: 8) {
                CachedImage(urlString: p.coverUrl ?? cover) { img in img.resizable().scaledToFill() } placeholder: {
                    BuddyIcon(name: service ? .eventos : .productos, size: 28)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paleSage)
                }
                .frame(width: 150, height: 150).clipShape(RoundedRectangle(cornerRadius: 18))
                .overlay(alignment: .topLeading) {
                    if service {
                        Text("Servicio").buddyFont(11, .bold).foregroundStyle(Color(hex: "8A3F14"))
                            .padding(.horizontal, 8).frame(height: 24)
                            .background(Color(hex: "FBE7DA"), in: Capsule()).padding(8)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.name).buddyFont(14, .bold).foregroundStyle(Color.verde900).lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if s.count > 1 {
                        Text("\(s.count) \(service ? "opciones" : "presentaciones")").buddyFont(12).foregroundStyle(Color.inkMuted)
                    } else if let l = s.first?.label, !l.isEmpty {
                        Text(l).buddyFont(12).foregroundStyle(Color.inkMuted).lineLimit(1)
                    }
                    if let low = prices.min() {
                        Text((Set(prices).count > 1 ? "Desde " : "") + PlaceGuideDetailSheet.soles(low))
                            .buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(width: 150, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    // MARK: Productos y servicios

    private func shown(_ p: FincasProduct) -> [FincasProduct.Presentation] {
        (p.presentations ?? []).filter { $0.visible != false }
    }
    private func isService(_ p: FincasProduct) -> Bool {
        let s = shown(p)
        return (!s.isEmpty && s.allSatisfy { OfferUnits.isService($0.unit ?? "") }) || HomeRowsView.isServiceCategory(card.category)
    }

    private var productsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Productos y servicios", eyebrow: "LO QUE OFRECE", link: "Ver \(products.count)") {
                allProducts = BusinessProductsRoute(card: card)
            }
            VStack(spacing: 0) {
                ForEach(Array(products.prefix(3).enumerated()), id: \.element.id) { i, p in
                    if i > 0 { Divider().padding(.leading, 84) }
                    productRow(p)
                }
            }
            .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private func productRow(_ p: FincasProduct) -> some View {
        let s = shown(p)
        let service = isService(p)
        let prices = s.compactMap(\.price)
        let cover = s.first.flatMap { $0.photos?.first?.url ?? $0.photoUrl } ?? p.coverUrl
        return Button { productRoute = ProductDetailRoute(card: card, product: p, presId: nil) } label: {
            HStack(spacing: 12) {
                CachedImage(urlString: p.coverUrl ?? cover) { img in img.resizable().scaledToFill() } placeholder: {
                    BuddyIcon(name: service ? .eventos : .productos, size: 24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paleSage)
                }
                .frame(width: 60, height: 60).clipShape(RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 2) {
                    if service { Text("Servicio").buddyFont(11, .bold).foregroundStyle(Color.terracota600) }
                    Text(p.name).buddyFont(15, .bold).foregroundStyle(Color.verde900).lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if s.count > 1 {
                        Text("\(s.count) \(service ? "opciones" : "presentaciones")").buddyFont(13).foregroundStyle(Color.inkMuted)
                    } else if let l = s.first?.label, !l.isEmpty, !service {
                        Text(l).buddyFont(13).foregroundStyle(Color.inkMuted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let low = prices.min() {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text((Set(prices).count > 1 ? "Desde " : "") + PlaceGuideDetailSheet.soles(low))
                            .buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                        if service, s.count == 1, let l = s.first?.label, !l.isEmpty {
                            Text(l.hasPrefix("1 ") ? "por " + l.dropFirst(2) : l).buddyFont(12).foregroundStyle(Color.inkMuted)
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Fotos del negocio

    private var photosSection: some View {
        let side = (UIScreen.main.bounds.width - 40 - 16) / 3
        let urls = ownerUrls
        return VStack(alignment: .leading, spacing: 12) {
            // Solo las fotos del negocio; las de viajeros van en Comunidad.
            sectionTitle((info?.touristKind != nil ? "Cómo es el lugar" : "Cómo es por dentro"), eyebrow: "FOTOS", link: urls.count > 3 ? "Ver \(urls.count)" : nil) {
                fullGallery = GalleryRoute(photos: urls)
            }
            photoRow(urls, side: side)
        }
    }

    private func photoRow(_ urls: [String], side: CGFloat) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(urls.prefix(3).enumerated()), id: \.offset) { i, url in
                Button { presentPhotoViewer { viewer = PhotoSet(photos: urls, start: i, zoom: "r") } } label: {
                    Color.paleSage.frame(width: side, height: side)
                        .overlay(CachedImage(urlString: url) { img in img.resizable().scaledToFill() } placeholder: { Color.paleSage })
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .photoFrame("r|\(url)", in: photoFrames, cornerRadius: 14)
                        .overlay {
                            if i == 2 && urls.count > 3 {
                                RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.45))
                                Text("+\(urls.count - 3)").buddyFont(18, .bold).foregroundStyle(.white)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Foto \(i + 1) de \(urls.count)")
            }
        }
    }

    // MARK: Horario

    private func hoursSection(_ hours: [DayHours]) -> some View { PlaceHoursSection(hours: hours) }

    // MARK: Para tu visita

    private var payments: [String] { info?.paymentMethods ?? [] }
    private var attendant: APIClient.SpotInfo.Attendant? {
        guard let a = info?.attendant, a.name != nil || a.replyTime != nil else { return nil }
        return a
    }
    private var hasVisitInfo: Bool { !payments.isEmpty || attendant != nil }

    private var visitSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Para tu visita")
            VStack(alignment: .leading, spacing: 14) {
                if let a = attendant {
                    HStack(spacing: 12) {
                        Text(PlacePublicInfo.initials(a.name ?? card.name))
                            .buddyFont(16, .bold).foregroundStyle(Color.verde900)
                            .frame(width: 44, height: 44).background(Color.salvia100, in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Te atiende \(a.name ?? readableBusinessName(card.name))").buddyFont(15, .semibold).foregroundStyle(Color.verde900)
                            if let r = a.replyTime { Text(r).buddyFont(13).foregroundStyle(Color.inkMuted) }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if !payments.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Formas de pago").buddyFont(15, .semibold).foregroundStyle(Color.verde900)
                        FlowLayoutTags(tags: payments.map(PaymentMethod.label), style: .outline)
                    }
                }
                Text("Pagas directamente al negocio. Buddy no cobra.")
                    .buddyFont(13).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    // MARK: Ubicación (tarjeta compartida con el lugar turístico)

    /// «Cómo llegar» del lugar turístico: el mapa del negocio y, debajo, los pasos.
    private func touristLocationSection(_ v: APIClient.VisitInfo) -> some View {
        // Mapa pequeño junto al último paso; tocarlo abre el mapa de Inicio con el lugar elegido (Keyla, 3 Dic 2026).
        TouristHowToGet(visit: v, placeName: readableBusinessName(card.name),
                        coordinate: CLLocationCoordinate2D(latitude: card.lat ?? 0, longitude: card.lng ?? 0),
                        mapSymbol: card.category.map { CategoryIcon.symbol(for: $0) } ?? "mappin",
                        reference: info?.reference,
                        onTransport: { showTransport = true },
                        onMap: { showMap = true })
    }

    private var locationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Ubicación")
            PlaceLocationCardView(card: card)
        }
    }

    // MARK: Comunidad

    @ViewBuilder private var communitySection: some View {
        let photos = travelerPhotos
        if !photos.isEmpty || (Session.isVerified && !isOwner) {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("Lo que comparten los viajeros", eyebrow: "COMUNIDAD",
                             link: communityCount <= CommunityPhotoRow.tilesShown(canUpload: Session.isVerified && !isOwner)
                                ? nil : "Ver \(communityCount)") {
                    community = PlaceCommunityRoute(spotId: spotId, placeName: card.name,
                                                    canUpload: Session.isVerified && !isOwner)
                }
                CommunityPhotoRow(visits: (gallery?.visits ?? []).filter { !ownerUrls.contains($0.coverPhoto ?? "") },
                                  spotId: spotId, placeName: card.name, placeCover: card.coverUrl,
                                  canUpload: Session.isVerified && !isOwner,
                                  onOpen: { community = PlaceCommunityRoute(spotId: spotId, placeName: card.name,
                                                                            canUpload: Session.isVerified && !isOwner) },
                                  onUploaded: { gallery = try? await APIClient.shared.fetchSpotGallery(spotId: spotId) })
            }
        }
    }

    // MARK: Barra de abajo (como ProductDetailView)

    @ViewBuilder private var bottomBar: some View {
        // Barra «Escribir» quitada para viajeros (Keyla, 3 Dic 2026); el dueño mantiene «Editar».
        if isOwner && ownerEditRoute != nil {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(readableBusinessName(card.name)).buddyFont(16, .heavy).foregroundStyle(Color.verde900).lineLimit(1)
                    if let o = openText {
                        Text(o.text).buddyFont(12, .semibold)
                            .foregroundStyle(o.open ? Color.success : Color.inkMuted).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    if isOwner { editing = ownerEditRoute } else { openChat() }
                } label: {
                    Text(isOwner ? "Editar" : "Escribir").buddyFont(16, .bold).foregroundStyle(.white)
                        .padding(.horizontal, 28).frame(minHeight: 52)
                        .background(Color.verde900, in: Capsule())
                }
                .buttonStyle(.plain)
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

    // MARK: Acciones y carga

    private func openChat() {
        chatTarget = BusinessChatTarget(spotId: spotId, title: card.name,
                                        card: BizCard(kind: "place", title: card.name, subtitle: card.category, spotId: spotId),
                                        photoUrl: card.coverUrl, category: card.category)
    }

    private func openDirections() {
        guard let la = card.lat, let lo = card.lng else { return }
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: la, longitude: lo)))
        item.name = readableBusinessName(card.name)
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
    }

    private func loadProducts() async {
        // Sin señal se queda lo que ya se mostraba.
        guard let page = try? await APIClient.shared.fetchSpotProducts(spotId: spotId) else { if !ready { linked = false }; return }
        products = page.items
        linked = page.linked != false
    }

    /// Segunda vez: la última versión guardada al instante y se actualiza en silencio.
    private func open() async {
        let t0 = Date(), cached = PageCache.business[spotId] != nil
        if let c = PageCache.business[spotId] {
            products = c.products; linked = c.linked; gallery = c.gallery; touristVisit = c.visit
            ready = true
            await load()
        } else {
            await load()
            await PageLoader.preload(heroPhotos.first)
            withAnimation(.easeOut(duration: 0.2)) { ready = true }
        }
        if !cached, !Task.isCancelled { Telemetry.track(.screenLoaded(.place, ms: Cronometro.ms(desde: t0), fromCache: false)) }
        PageCache.business[spotId] = .init(products: products, linked: linked, gallery: gallery, visit: touristVisit)
    }

    private func load() async {
        async let i: Void = infoStore.load(spotId)
        async let o: Void = ownerStore.load(spotId)
        async let g = try? APIClient.shared.fetchSpotGallery(spotId: spotId)
        async let p: Void = loadProducts()
        if let x = await g { gallery = x }
        _ = await (i, o, p)
        // Todo negocio puede tener «Cómo llegar» (Keyla, 3 Dic 2026): se lee siempre.
        if let v = try? await APIClient.shared.fetchVisitInfo(spotId: spotId) { touristVisit = v }
    }

    /// Carga la ficha sin abrirla: las listas la dejan lista para que se abra al
    /// instante la primera vez (Keyla, 13 Dic 2026).
    static func prefetch(_ card: APIPlaceCard) async {
        let id = card.id.lowercased()
        guard PageCache.business[id] == nil else { return }
        async let i: Void = SpotInfoStore.shared.load(id)
        async let o: Void = OwnerPhotoStore.shared.load(id)
        async let g = try? APIClient.shared.fetchSpotGallery(spotId: id)
        async let p = try? APIClient.shared.fetchSpotProducts(spotId: id)
        async let v = try? APIClient.shared.fetchVisitInfo(spotId: id)
        let page = await p
        guard let page else { _ = await (i, o); return }   // sin señal: no se guarda nada a medias
        let gallery = await g, visit = await v
        _ = await (i, o)
        if let u = card.coverUrl { await PageLoader.preload(u) }
        PageCache.business[id] = .init(products: page.items, linked: page.linked != false, gallery: gallery, visit: visit)
    }

    /// La entrada sale siempre de la fila «Entrada» del negocio (una sola fuente).
    private var touristEntryText: String? {
        guard let e = info?.entry else { return nil }
        guard e.charges, let from = e.fromPrice else { return "Gratis" }
        return (e.rates.count > 1 ? "Desde " : "") + EntryInfo.money(from)
    }
}

// MARK: - Carga de fichas: loader y última versión en memoria (Keyla, 3 Dic 2026)

/// Lo ya cargado de cada ficha, mientras la app está abierta: abrirla otra vez es inmediato.
@MainActor enum PageCache {
    struct Business { var products: [FincasProduct]; var linked: Bool; var gallery: APIPlaceGallery?; var visit: APIClient.VisitInfo? }
    struct Tourist {
        var visit: APIClient.VisitInfo?; var about: String?; var gallery: APIPlaceGallery?
        var nearby: [APIPlaceCard]; var nearbyCharging: [String: String]
        var transport: APIPlaceCard?; var guide: APIPlaceCard?
    }
    static var business: [String: Business] = [:]
    static var tourist: [String: Tourist] = [:]
}

/// Pantalla de carga de una ficha: fondo, botón volver y el indicador al centro.
struct PageLoader: View {
    /// true en el lugar turístico: la hoja sube 28 pt sobre la foto, como la página real.
    var tourist = false
    let onBack: () -> Void
    var body: some View {
        // Esqueleto con la forma de cada ficha (Keyla, 3 y 4 Dic 2026): la foto entera mide
        // 430 pt como la galería real; debajo, las mismas secciones que la página.
        VStack(alignment: .leading, spacing: 0) {
            SkeletonBox().frame(height: 430)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: tourist ? 0 : 28, bottomTrailingRadius: tourist ? 0 : 28))
            VStack(alignment: .leading, spacing: 14) {
                SkeletonBox(cornerRadius: 4).frame(width: 150, height: 12)
                SkeletonBox(cornerRadius: 8).frame(width: 250, height: 32)
                SkeletonBox(cornerRadius: 4).frame(width: 210, height: 14)
                if tourist {
                    // Sobre el lugar
                    SkeletonBox(cornerRadius: 6).frame(width: 150, height: 22).padding(.top, 18)
                    SkeletonBox(cornerRadius: 4).frame(height: 14)
                    SkeletonBox(cornerRadius: 4).frame(height: 14)
                    SkeletonBox(cornerRadius: 4).frame(width: 200, height: 14)
                    // Lo que dicen los viajeros
                    SkeletonBox(cornerRadius: 4).frame(width: 100, height: 12).padding(.top, 14)
                    SkeletonBox(cornerRadius: 6).frame(width: 230, height: 22)
                    SkeletonBox(cornerRadius: 26).frame(maxWidth: .infinity).frame(height: 46)
                } else {
                    // Cómo llegar: título y la tarjeta con el mapa pequeño
                    SkeletonBox(cornerRadius: 6).frame(width: 150, height: 24).padding(.top, 22)
                    SkeletonBox(cornerRadius: 20).frame(maxWidth: .infinity).frame(height: 180)
                }
            }
            .padding(.horizontal, 20).padding(.top, tourist ? 24 : 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.lienzo, in: UnevenRoundedRectangle(topLeadingRadius: tourist ? 28 : 0, topTrailingRadius: tourist ? 28 : 0))
            .offset(y: tourist ? -28 : 0)
            Spacer(minLength: 0)
        }
        .ignoresSafeArea(edges: .top)
        .background(Color.lienzo.ignoresSafeArea())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cargando")
        .transition(.opacity)
    }

    private var tile: some View {
        SkeletonBox(cornerRadius: 18).frame(maxWidth: .infinity).frame(height: 68)
    }

    /// Baja la foto principal antes de mostrar la ficha (máx. 4 s: con poca señal no se espera más).
    static func preload(_ url: String?) async {
        guard let s = url, let u = URL(string: s) else { return }
        await withTaskGroup(of: Void.self) { g in
            g.addTask { _ = await ImageCache.shared.load(u) }
            g.addTask { try? await Task.sleep(nanoseconds: 4_000_000_000) }
            await g.next(); g.cancelAll()
        }
    }
}

// MARK: - «Ver N» productos: la pestaña Productos de siempre, como pantalla propia

struct BusinessProductsRoute: Hashable { let card: APIPlaceCard }

struct BusinessProductsScreen: View {
    let card: APIPlaceCard
    @Environment(\.dismiss) private var dismiss

    private var place: Place {
        var p = APIPlaceGuideSpot(id: card.id, name: card.name, lat: card.lat ?? 0, lng: card.lng ?? 0, coverUrl: card.coverUrl).asPlace
        p.categoryName = card.category
        return p
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                CircleBackButton { dismiss() }
                Text("Productos y servicios").buddyFont(18, .heavy).foregroundStyle(Color.verde900)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, Spacing.edge)
            .padding(.top, 8)
            PlaceGuideDetailSheet(
                place: place, destinationId: card.destinationId, buddyPresenceText: nil,
                isFavorite: false, onToggleFavorite: {},
                onNavigate: {}, onClose: { dismiss() },
                expanded: true, showsClose: false, productsOnly: true
            )
        }
        .background(Color.surface.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

extension APIPlaceCard {
    /// Tarjeta mínima de un negocio a partir del pin del mapa (sin pedir nada al servidor).
    @MainActor static func minimal(id: String, name: String, category: String?, coverUrl: String?,
                        lat: Double?, lng: Double?, destinationId: String?) -> APIPlaceCard? {
        let id = id.lowercased()
        if let c = SpotsStore.shared.spots.first(where: { $0.id.lowercased() == id })
            ?? SavedStore.shared.places.first(where: { $0.id.lowercased() == id }) { return c }
        var json: [String: Any] = ["id": id, "name": name, "photoCount": 0, "isNew": false, "buddyCount": 0, "buddies": []]
        if let category { json["category"] = category }
        if let coverUrl { json["coverUrl"] = coverUrl }
        if let lat { json["lat"] = lat }
        if let lng { json["lng"] = lng }
        if let destinationId { json["destinationId"] = destinationId }
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(APIPlaceCard.self, from: data)
    }
}


/// Mapa pequeño con el pin, la dirección, «Cómo llegar» y «Copiar dirección».
/// La misma tarjeta en la ficha del negocio y en la del lugar turístico (Keyla, 2 Dic 2026).
struct PlaceLocationCardView: View {
    let card: APIPlaceCard
    @State private var address: String?
    @State private var copied = false

    var body: some View {
        let coord = CLLocationCoordinate2D(latitude: card.lat ?? 0, longitude: card.lng ?? 0)
        VStack(alignment: .leading, spacing: 0) {
            BuddyMap(camera: .constant(.region(MKCoordinateRegion(center: coord, latitudinalMeters: 600, longitudinalMeters: 600))),
                     pins: [BuddyMapPin(id: "lugar", coordinate: coord, anchor: .bottom) { _ in
                         BuddyDropPin(symbol: card.category.map { CategoryIcon.symbol(for: $0) } ?? "mappin")
                     }],
                     showsUserLocation: false, interactive: false)
                .frame(height: 120)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(address ?? "Villa Rica, Oxapampa, Pasco")
                    .buddyFont(14, .semibold).foregroundStyle(Color.verde900)
                HStack(spacing: 10) {
                    Button(action: openDirections) {
                        Text("Cómo llegar").buddyFont(14, .semibold).foregroundStyle(.white)
                            .padding(.horizontal, 18).frame(minHeight: 40)
                            .background(Color.verde900, in: Capsule())
                    }
                    .buttonStyle(.pressable)
                    Button {
                        UIPasteboard.general.string = address ?? "\(coord.latitude), \(coord.longitude)"
                        Haptic.success(); copied = true
                    } label: {
                        Text(copied ? "Copiada" : "Copiar dirección").buddyFont(14, .semibold)
                            .foregroundStyle(Color.verde900)
                            .padding(.horizontal, 18).frame(minHeight: 40)
                            .overlay(Capsule().strokeBorder(Color.border, lineWidth: 1))
                    }
                    .buttonStyle(.pressable)
                }
                .padding(.top, 8)
            }
            .padding(14)
        }
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.border, lineWidth: 1))
        .task(id: card.id) {
            guard address == nil, let la = card.lat, let lo = card.lng else { return }
            address = await Self.streetAddress(lat: la, lng: lo)
        }
    }

    /// «Calle, Villa Rica, Oxapampa, Pasco» o nil. Solo la calle: a veces Apple devuelve
    /// un distrito («Pozuzo») como si fuera la calle. También lo usa la ficha turística.
    static func streetAddress(lat: Double, lng: Double) async -> String? {
        let marks = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: lat, longitude: lng))
        let districts = ["pozuzo", "oxapampa", "villa rica", "chontabamba", "huancabamba",
                         "palcazu", "puerto bermudez", "puerto bermúdez", "constitucion", "constitución"]
        guard let street = marks?.first?.thoroughfare, !street.isEmpty,
              !districts.contains(street.lowercased()) else { return nil }
        return "\(street), Villa Rica, Oxapampa, Pasco"
    }

    private func openDirections() {
        guard let la = card.lat, let lo = card.lng else { return }
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: la, longitude: lo)))
        item.name = card.name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
    }
}

// MARK: - Ficha · Lo que comparten los viajeros («Ver N»), 2 Dic 2026
// Una sola pantalla para la ficha del negocio y la del lugar turístico. Una tarjeta por
// publicación (visita) de la galería del lugar; toca y abre la Publicación de siempre.

struct PlaceCommunityRoute: Hashable, Identifiable {
    let spotId: String
    let placeName: String
    /// Dueño o sin sesión: sin la barra «Subir», como la tarjeta de la ficha.
    let canUpload: Bool
    var id: String { spotId }
}

struct PlaceCommunityView: View {
    let route: PlaceCommunityRoute
    @Environment(\.dismiss) private var dismiss
    @State private var gallery: APIPlaceGallery?
    @State private var post: TripPostRoute?
    @State private var opening: String?
    @State private var fallback: BusinessPageView.PhotoSet?
    @State private var showCapture = false
    @State private var working = false
    @State private var failed = false

    /// Publicaciones con fotos, las más recientes primero.
    private var visits: [APIPlaceVisit] {
        (gallery?.visits ?? []).filter { $0.coverPhoto != nil }
            .sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if gallery == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                } else if visits.isEmpty {
                    Text("Todavía no hay publicaciones de viajeros aquí.")
                        .buddyFont(15).foregroundStyle(Color.inkMuted).padding(.top, 20)
                } else {
                    masonry
                }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background(Color.lienzo.ignoresSafeArea())
        .statusBarScrim(Color.lienzo)
        .safeAreaInset(edge: .bottom, spacing: 0) { if route.canUpload { uploadBar } }
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .journeyPublished)) { _ in Task { await load() } }
        .fullScreenCover(item: $fallback) { s in PlacePhotoViewer(photos: s.photos, inicial: s.start) }
        .navigationDestination(item: $post) { r in TripCommentsView(journey: r.journey, photoUrl: r.photoUrl, post: true,
                                                                            authorName: r.authorName, authorAvatar: r.authorAvatar) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                CircleBackButton { dismiss() }
                VStack(alignment: .leading, spacing: 2) {
                    ProductEyebrow(text: "\(readableBusinessName(route.placeName)) · COMUNIDAD")
                    Text("Lo que comparten los viajeros").buddyFont(22, .heavy).foregroundStyle(Color.verde900)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            // Sin «Más gustadas»: la galería no trae me gusta (se muestra cuando exista el dato).
            HStack {
                Text("Recientes").buddyFont(14, .semibold).foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(minHeight: 34)
                    .background(Color.verde900, in: Capsule())
                    .accessibilityAddTraits(.isSelected)
                Spacer()
                if !visits.isEmpty {
                    Text("\(visits.count) \(visits.count == 1 ? "publicación" : "publicaciones")")
                        .buddyFont(13).foregroundStyle(Color.inkMuted)
                }
            }
        }
    }

    private var masonry: some View {
        let list = visits
        let colW = (UIScreen.main.bounds.width - 40 - 12) / 2
        return HStack(alignment: .top, spacing: 12) {
            ForEach(0..<2, id: \.self) { col in
                VStack(spacing: 14) {
                    ForEach(Array(list.enumerated()).filter { $0.offset % 2 == col }, id: \.element.journeyId) { _, v in
                        card(v, width: colW)
                    }
                }
                .frame(width: colW, alignment: .top)
            }
        }
    }

    private func card(_ v: APIPlaceVisit, width: CGFloat) -> some View {
        let name = v.traveler?.fullName ?? "Viajero"
        return Button { open(v) } label: {
            VStack(alignment: .leading, spacing: 8) {
                // Foto entera, con su proporción real.
                CachedImage(urlString: v.coverPhoto) { img in img.resizable().scaledToFit() } placeholder: {
                    Color.paleSage.frame(height: width * 1.2)
                }
                .frame(width: width)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .overlay { if opening == v.journeyId { ProgressView().tint(.white) } }
                HStack(spacing: 8) {
                    CachedImage(urlString: v.traveler?.avatarUrl) { img in img.resizable().scaledToFill() } placeholder: {
                        Text(String(name.prefix(1)).uppercased()).buddyFont(11, .bold).foregroundStyle(Color.verde900)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.salvia100)
                    }
                    .frame(width: 24, height: 24).clipShape(Circle())
                    VStack(alignment: .leading, spacing: 0) {
                        Text(name).buddyFont(13, .semibold).foregroundStyle(Color.verde900).lineLimit(1)
                        if v.createdAt != nil {
                            Text(BuddyFormat.timeAgo(v.createdAt)).buddyFont(12).foregroundStyle(Color.inkMuted).lineLimit(1)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("Publicación de \(name)")
    }

    private var uploadBar: some View {
        HStack(spacing: 12) {
            BuddyIcon(name: .fotos, size: 20, duotone: false)
                .frame(width: 44, height: 44).background(Color.salvia50, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("¿Pasaste por aquí?").buddyFont(15, .semibold).foregroundStyle(Color.verde900)
                Text(failed ? "No se pudo subir. Intenta de nuevo." : "Tu foto queda etiquetada en \(readableBusinessName(route.placeName))")
                    .buddyFont(12).foregroundStyle(failed ? Color.errorRed : Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { showCapture = true } label: {
                Group { if working { ProgressView().tint(.white) } else { Text("Subir") } }
                    .buddyFont(15, .bold).foregroundStyle(.white)
                    .padding(.horizontal, 22).frame(minHeight: 48)
                    .background(Color.verde900, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(working)
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24)
                .fill(Color.white)
                .shadow(color: .black.opacity(0.06), radius: 8, y: -4)
                .ignoresSafeArea(edges: .bottom)
        )
        // La misma subida que TravelerPhotoUploadCard.
        .photoCapture(isPresented: $showCapture, maxCount: 10) { datas in
            guard !datas.isEmpty else { return }
            working = true; failed = false
            Task {
                let ok = await TravelerPhotoUpload.upload(spotId: route.spotId, datas: datas)
                if ok { Haptic.success(); await load() }
                await MainActor.run { working = false; failed = !ok }
            }
        }
    }

    /// Como «Fotos de viajeros» en el panel: pide el trip y abre su Publicación.
    private func open(_ v: APIPlaceVisit) {
        guard opening == nil else { return }
        opening = v.journeyId
        Task {
            if let j = try? await APIClient.shared.fetchJourney(id: v.journeyId) {
                post = TripPostRoute(journey: j, photoUrl: v.coverPhoto,
                                     authorName: v.traveler?.fullName, authorAvatar: v.traveler?.avatarUrl)
            } else {
                // Sin señal: al menos las fotos de esa publicación.
                fallback = BusinessPageView.PhotoSet(photos: v.photos, start: 0)
            }
            opening = nil
        }
    }

    private func load() async {
        if let g = try? await APIClient.shared.fetchSpotGallery(spotId: route.spotId) { gallery = g }
        else if gallery == nil { gallery = APIPlaceGallery.empty }
    }
}

extension APIPlaceGallery {
    static let empty = APIPlaceGallery(visits: [], totalPhotos: 0, buddyCount: 0, travelerCount: 0, hasMore: false)
}

// MARK: - Fila de Comunidad en la ficha (negocio y lugar turístico)

/// Fotos de viajeros con el avatar de quien la subió y, al final, «¿Fuiste? Recomiéndalo»
/// del mismo tamaño (la misma subida que TravelerPhotoUploadCard).
struct CommunityPhotoRow: View {
    let visits: [APIPlaceVisit]
    let spotId: String
    var placeName: String = ""
    var placeCover: String? = nil
    let canUpload: Bool
    let onOpen: () -> Void
    var onUploaded: () async -> Void = {}
    /// Diseño «Lugar turístico · Ficha completa» (Keyla, 3 Dic 2026): 3 fotos 3:4, la
    /// tercera con «+N» si hay más, y debajo el botón «¿Fuiste? Comparte tu foto».
    var grid = false
    @State private var showCapture = false
    @State private var working = false
    @State private var post: TripPostRoute?
    @State private var opening: String?
    @State private var fallback: BusinessPageView.PhotoSet?

    /// Cuántas publicaciones caben en la fila: «Ver N» solo si hay más.
    static func tilesShown(canUpload: Bool) -> Int { canUpload ? 2 : 3 }

    var body: some View {
        let withPhoto = visits.filter { $0.coverPhoto != nil }
        let side = (UIScreen.main.bounds.width - 40 - 16) / 3
        let shown = Array(withPhoto.prefix(grid ? 3 : Self.tilesShown(canUpload: canUpload)))
        if !shown.isEmpty || canUpload {
            Group {
                if grid { gridContent(shown: shown, total: withPhoto.count) } else { rowContent(shown: shown, side: side) }
            }
                .navigationDestination(item: $post) { r in
                    TripCommentsView(journey: r.journey, photoUrl: r.photoUrl, post: true,
                                     authorName: r.authorName, authorAvatar: r.authorAvatar)
                }
                .fullScreenCover(item: $fallback) { s in PlacePhotoViewer(photos: s.photos, inicial: s.start) }
                // «¿Fuiste? Recomiéndalo» abre el mismo formulario que «Recomendar»
                // con este lugar ya elegido (Keyla, 4 Dic 2026).
                .fullScreenCover(isPresented: $showCapture, onDismiss: { Task { await onUploaded() } }) {
                    RecomendarLugarView(firstName: nil,
                                        startPlace: RecommendDraft(title: placeName, spotId: spotId),
                                        startCover: placeCover)
                }
        }
    }

    @ViewBuilder private func gridContent(shown: [APIPlaceVisit], total: Int) -> some View {
        VStack(spacing: 12) {
            if !shown.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, v in
                        let more = (i == 2 && total > 3) ? total - 2 : 0
                        Button { more > 0 ? onOpen() : openPost(v) } label: {
                            Color.paleSage.aspectRatio(3 / 4, contentMode: .fit)
                                .overlay(CachedImage(urlString: v.coverPhoto) { img in img.resizable().scaledToFill() } placeholder: { Color.paleSage })
                                .overlay { if more > 0 {
                                    Color(hex: "D9D7CE")
                                    Text("+\(more)").buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                                } }
                                .overlay { if opening == v.journeyId { ProgressView().tint(.white) } }
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(more > 0 ? "Ver \(total) fotos" : "Foto de \(v.traveler?.fullName ?? "un viajero")")
                    }
                }
            }
            if canUpload {
                Button { showCapture = true } label: {
                    HStack(spacing: 8) {
                        if working { ProgressView() } else { Image(systemName: "camera").buddyFont(16, .semibold) }
                        Text("¿Fuiste? Recomiéndalo").buddyFont(14, .bold)
                    }
                    .foregroundStyle(Color.verde900)
                    .frame(maxWidth: .infinity).frame(height: 46)
                    .overlay(Capsule().strokeBorder(Color.verde900, lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(.pressable)
                .disabled(working)
            }
        }
    }

    @ViewBuilder private func rowContent(shown: [APIPlaceVisit], side: CGFloat) -> some View {
            HStack(spacing: 8) {
                ForEach(shown) { v in
                    // Toca y abre ESA publicación (Keyla, 2 Dic 2026).
                    Button { openPost(v) } label: {
                        Color.paleSage.frame(width: side, height: side)
                            .overlay(CachedImage(urlString: v.coverPhoto) { img in img.resizable().scaledToFill() } placeholder: { Color.paleSage })
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .overlay(alignment: .bottomLeading) { avatar(v).padding(6) }
                            .overlay { if opening == v.journeyId { ProgressView().tint(.white) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Foto de \(v.traveler?.fullName ?? "un viajero")")
                }
                if canUpload {
                    Button { showCapture = true } label: {
                        VStack(spacing: 6) {
                            Group {
                                if working { ProgressView() }
                                else { Image(systemName: "plus").buddyFont(16, .bold).foregroundStyle(Color.verde900) }
                            }
                            .frame(width: 36, height: 36).background(Color.salvia50, in: Circle())
                            Text("¿Fuiste? Recomiéndalo").buddyFont(12, .semibold).foregroundStyle(Color.verde900)
                                .multilineTextAlignment(.center).minimumScaleFactor(0.8)
                        }
                        .padding(6)
                        .frame(width: side, height: side)
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .disabled(working)
                }
            }
    }

    private func openPost(_ v: APIPlaceVisit) {
        guard opening == nil else { return }
        opening = v.journeyId
        Task {
            if let j = try? await APIClient.shared.fetchJourney(id: v.journeyId) {
                post = TripPostRoute(journey: j, photoUrl: v.coverPhoto,
                                     authorName: v.traveler?.fullName, authorAvatar: v.traveler?.avatarUrl)
            } else {
                fallback = BusinessPageView.PhotoSet(photos: v.photos, start: 0)
            }
            opening = nil
        }
    }

    private func avatar(_ v: APIPlaceVisit) -> some View {
        let name = v.traveler?.fullName ?? "V"
        return CachedImage(urlString: v.traveler?.avatarUrl) { img in img.resizable().scaledToFill() } placeholder: {
            Text(String(name.prefix(1)).uppercased()).buddyFont(13, .bold).foregroundStyle(Color.verde900)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.salvia100)
        }
        .frame(width: 34, height: 34).clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
    }
}


// MARK: - Secciones de lugar turístico para un negocio (Keyla, 3 Dic 2026)
// Mismo dibujo que TouristPlaceView: recuadros, «Cómo llegar · paso a paso» y «Qué llevar».

struct TouristFactsGrid: View {
    let visit: APIClient.VisitInfo
    var entryText: String? = nil
    var body: some View {
        let facts: [(String, String, String)] = [
            (entryText ?? visit.entryFee).map { ("Entrada", $0, "ticket") },
            visit.walkMinutes.map { ("Caminata", "\($0) min", "figure.walk") },
            visit.difficulty.map { ("Dificultad", APIClient.VisitInfo.label(difficulty: $0), "mountain.2") },
            visit.bestTime.map { ("Mejor momento", $0, "sun.max") },
        ].compactMap { $0 }
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
            ForEach(facts, id: \.0) { f in
                HStack(spacing: 10) {
                    Image(systemName: f.2).font(.system(size: 19)).foregroundStyle(Color.verde900).frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.0).font(.system(size: 12)).foregroundStyle(Color.inkMuted)
                        Text(f.1).font(.system(size: 15, weight: .heavy))
                            .foregroundStyle(f.0 == "Entrada" && f.1 == "Gratis" ? Color.success : Color.verde900)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(12)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private func touristSectionTitle(_ title: String, eyebrow: String? = nil) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        if let eyebrow { Text(eyebrow).font(.system(size: 11, weight: .bold)).tracking(1.1).foregroundStyle(Color.terracota600) }
        Text(title).font(.system(size: 20, weight: .heavy)).tracking(-0.3).foregroundStyle(Color.verde900)
            .accessibilityAddTraits(.isHeader)
    }
}

struct TouristHowToGet: View {
    let visit: APIClient.VisitInfo
    let placeName: String
    var showsTitle = true
    var coordinate: CLLocationCoordinate2D? = nil
    var mapSymbol = "mappin"
    /// Dirección o referencia de la ubicación (Mi negocio · Ubicación).
    var reference: String? = nil
    /// Abre la lista de transporte; nil = no hay transporte en la zona y la fila no sale.
    var onTransport: (() -> Void)? = nil
    var onMap: (() -> Void)? = nil
    var body: some View {
        if !visit.steps.isEmpty || visit.hasSignal != nil || coordinate != nil {
            VStack(alignment: .leading, spacing: 14) {
                if showsTitle { touristSectionTitle("Cómo llegar") }
                VStack(alignment: .leading, spacing: 0) {
                    if let start = visit.startPoint, !visit.steps.isEmpty {
                        Text("Desde \(start)").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.inkMuted)
                            .padding(.bottom, 10)
                    }
                    ForEach(Array(visit.steps.enumerated()), id: \.offset) { i, s in
                        HStack(alignment: .top, spacing: 12) {
                            VStack(spacing: 4) {
                                Text("\(i + 1)").font(.system(size: 13, weight: .heavy)).foregroundStyle(.white)
                                    .frame(width: 28, height: 28).background(Color.verde900, in: Circle())
                                Rectangle().fill(Color(hex: "E4E2DA")).frame(width: 2).frame(maxHeight: .infinity)
                            }
                            .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.verde900)
                                if let d = s.summary {
                                    Text(d).font(.system(size: 13)).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.bottom, 16)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    HStack(alignment: .top, spacing: 12) {
                        BuddyIcon(name: .distancia, size: 14, color: .white, duotone: false)
                            .frame(width: 28, height: 28).background(Color(hex: "C8642F"), in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(placeName).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.verde900)
                            if let r = reference?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
                                Text(r).font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                            }
                            if let sig = visit.hasSignal {
                                Text("Hay señal de celular: \(sig ? "sí" : "no")").font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if let c = coordinate {
                            Button { onMap?() } label: {
                                BuddyMap(camera: .constant(.region(MKCoordinateRegion(center: c, latitudinalMeters: 500, longitudinalMeters: 500))),
                                         pins: [BuddyMapPin(id: "lugar", coordinate: c, anchor: .bottom) { _ in BuddyDropPin(symbol: mapSymbol, selected: false) }],
                                         showsUserLocation: false, interactive: false)
                                    .allowsHitTesting(false)
                                    .frame(width: 84, height: 84)
                                    .clipShape(RoundedRectangle(cornerRadius: 14))
                                    .contentShape(RoundedRectangle(cornerRadius: 14))
                            }
                            .buttonStyle(.pressable)
                            .accessibilityLabel("Ver en el mapa")
                        }
                    }
                    if let onTransport {
                        Button(action: onTransport) {
                            HStack(spacing: 12) {
                                Image(systemName: "bus").font(.system(size: 17, weight: .medium)).foregroundStyle(Color.verde900)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("¿Necesitas transporte?").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.verde900)
                                    Text("Ve servicios de transporte en Buddy").font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted)
                            }
                            .padding(14)
                            .background(Color.hueso, in: RoundedRectangle(cornerRadius: 16))
                        }
                        .buttonStyle(.pressable)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
            }
        }
    }
}

/// Separador con eyebrow («TU VISITA», «DEL NEGOCIO») del tablero del lugar turístico.
struct TouristDivider: View {
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            Text(text).font(.system(size: 11, weight: .bold)).tracking(1.2).foregroundStyle(Color(hex: "A8521F")).fixedSize()
            Rectangle().fill(Color(hex: "DAD8CF")).frame(height: 1)
        }
        .padding(.bottom, -14)
        .accessibilityHidden(true)
    }
}

struct TouristBring: View {
    let visit: APIClient.VisitInfo
    var body: some View {
        if !visit.bring.isEmpty || visit.safetyNote != nil {
            VStack(alignment: .leading, spacing: 12) {
                touristSectionTitle("Qué llevar")
                if !visit.bring.isEmpty { FlowLayoutTags(tags: visit.bring, style: .outline) }
                if let note = visit.safetyNote {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color(hex: "8F4318"))
                        Text(note).font(.system(size: 13)).lineSpacing(2).foregroundStyle(Color(hex: "6E3412")).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(hex: "FBEFE6"), in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
    }
}


/// Horario de la ficha: la misma tarjeta en el negocio y en el lugar turístico (Keyla, 5 Dic 2026).
struct PlaceHoursSection: View {
    let hours: [DayHours]
    /// Horario resumido (tablero, Keyla 3 Dic 2026): «Hoy» arriba y luego los días
    /// seguidos con el mismo horario juntos («Lunes a viernes», «Sábado», «Todos los días»).
    var body: some View {
        let today = PlacePublicInfo.today
        let days = hours.sorted { $0.day < $1.day }
        func range(_ d: DayHours) -> String { d.open ? "\(HoursSummary.time(d.from)) – \(HoursSummary.time(d.to))" : "Cerrado" }
        var groups: [(label: String, value: String, open: Bool)] = []
        var i = 0
        while i < days.count {
            var j = i
            while j + 1 < days.count && range(days[j + 1]) == range(days[i]) { j += 1 }
            let label = (i == 0 && j == 6) ? "Todos los días"
                : i == j ? DayHours.names[i]
                : j == i + 1 ? "\(DayHours.names[i]) y \(DayHours.names[j].lowercased())"
                : "\(DayHours.names[i]) a \(DayHours.names[j].lowercased())"
            groups.append((label, range(days[i]), days[i].open))
            i = j + 1
        }
        let todayDay = days.first { $0.day == today }
        return VStack(alignment: .leading, spacing: 12) {
            touristSectionTitle("Horario")
            VStack(spacing: 0) {
                if let t = todayDay {
                    HStack {
                        Text("Hoy · \(DayHours.names[t.day].lowercased())").buddyFont(14, .heavy)
                        Spacer()
                        Text(range(t)).buddyFont(14, .bold)
                    }
                    .foregroundStyle(Color.verde900)
                    .padding(.horizontal, 16).frame(minHeight: 46)
                    .background(Color(hex: "E3F0E6"))
                }
                ForEach(Array(groups.enumerated()), id: \.offset) { _, g in
                    Divider().overlay(Color(hex: "EFEEE8"))
                    HStack {
                        Text(g.label).buddyFont(14).foregroundStyle(Color.inkMuted)
                        Spacer()
                        Text(g.value).buddyFont(14, .semibold).foregroundStyle(g.open ? Color.verde900 : Color.inkMuted)
                    }
                    .padding(.horizontal, 16).frame(minHeight: 44)
                }
            }
            .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Horario. \(PlacePublicInfo.nowText(hours)). \(HoursSummary.text(hours))")
        }
    }
}
