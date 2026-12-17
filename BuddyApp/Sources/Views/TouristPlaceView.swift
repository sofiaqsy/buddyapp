import SwiftUI
import MapKit

// MARK: - Lugar turístico · Ficha completa (Keyla, 1 Dic 2026)
// Tablero «Lugar turístico · Ficha completa» del rediseño. Miradores, naturaleza y
// plaza abren esta página con foto grande en vez del panel del mapa (los negocios
// siguen con su panel). Las secciones sin datos no se muestran.

/// Destino único para abrir un lugar desde cualquier lista: turístico → ficha
/// completa; negocio → ficha del negocio a pantalla completa (BusinessPageView). Así todas las entradas abren lo mismo.
struct PlaceDestination: View {
    let card: APIPlaceCard
    var onBack: (() -> Void)? = nil
    /// Desde dónde se abrió, y la búsqueda que llevó aquí (solo un id, nunca el texto).
    var source: TelemetryEvent.Source = .other
    var searchId: UUID? = nil
    @State private var counted = false
    var body: some View {
        page.onAppear {
            // Volver de un producto o del chat no es abrir el lugar otra vez.
            guard !counted else { return }
            counted = true
            Telemetry.track(.placeOpened(id: card.id.lowercased(), source, searchId: searchId))
        }
    }

    @ViewBuilder private var page: some View {
        if HomeRowsView.touristCategories.contains(HomeRowsView.categoryName(card)) {
            TouristPlaceView(card: card, onBack: onBack)
        } else {
            // Ficha del negocio a pantalla completa, sin mapa (Keyla, 2 Dic 2026).
            BusinessPageView(card: card, onBack: onBack)
        }
    }
}

/// La ficha de un lugar abierta ENCIMA de Buscar o de una lista: entra desde la
/// derecha sin cerrar lo de abajo, y Atrás vuelve a esa pantalla (13 Dic 2026).
struct PlaceCoverScreen: View {
    let card: APIPlaceCard
    var source: TelemetryEvent.Source = .other
    var searchId: UUID? = nil
    @Environment(\.slideDismiss) private var slideDismiss
    var body: some View {
        NavigationStack {
            // La ficha completa tarda en dibujarse: se mueve primero el esqueleto (liviano)
            // y la ficha entra al terminar el deslizamiento. Así responde al instante (Keyla, 13 Dic 2026).
            if mostrar {
                PlaceDestination(card: card, onBack: slideDismiss, source: source, searchId: searchId)
                    .toolbar(.hidden, for: .navigationBar)
            } else {
                PageLoader(tourist: HomeRowsView.touristCategories.contains(HomeRowsView.categoryName(card))) { slideDismiss?() }
                    .toolbar(.hidden, for: .navigationBar)
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(220))
            mostrar = true
        }
    }
    @State private var mostrar = false
}

struct TouristPlaceView: View {
    let card: APIPlaceCard

    /// Volver propio (abierta encima de Buscar): sale deslizando como esas pantallas.
    var onBack: (() -> Void)? = nil
    @Environment(\.dismiss) private var systemDismiss
    private func dismiss() { if let onBack { onBack() } else { systemDismiss() } }
    @ObservedObject private var infoStore = SpotInfoStore.shared
    @State private var visit: APIClient.VisitInfo? = nil
    @State private var showTransport = false
    @ObservedObject private var spotsStore = SpotsStore.shared
    /// Negocios de transporte de la zona, como en la ficha del negocio.
    private var transportPlaces: [APIPlaceCard] {
        spotsStore.spots.filter {
            ($0.category ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains("transport")
        }
    }
    @State private var showMap = false
    @State private var about: String? = nil
    @State private var gallery: APIPlaceGallery? = nil
    @State private var nearby: [APIPlaceCard] = []
    /// Negocios de «Cerca de aquí» que cobran su propia entrada.
    @State private var nearbyCharging: [String: String] = [:]   // id → «Entrada S/ 10.00»
    @State private var heroIndex = 0
    @State private var sharing: ShareTarget?
    @State private var viewerIndex: Int? = nil
    @State private var heroFrames = PhotoFrames()
    @State private var community: PlaceCommunityRoute? = nil
    /// Negocios reales para «¿Necesitas transporte?» y «Ve con un guía local»; sin uno, no se muestran.
    @State private var transport: APIPlaceCard? = nil
    @State private var guide: APIPlaceCard? = nil
    @State private var ready = false

    private var spotId: String { card.id.lowercased() }
    private var heroPhotos: [String] {
        var out: [String] = []
        for u in (card.coverUrls ?? []) + [card.coverUrl].compactMap({ $0 }) + (gallery?.visits.flatMap(\.photos) ?? [])
        where !u.isEmpty && !out.contains(u) { out.append(u) }
        return out
    }
    private var travelerPhotos: [String] { gallery?.visits.flatMap(\.photos) ?? [] }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                VStack(alignment: .leading, spacing: 30) {
                    titleBlock
                    // Mismos componentes que la ficha del negocio (Keyla, 5 Dic 2026).
                    if let v = visit, v.hasFacts { TouristFactsGrid(visit: v) }
                    if let v = visit, v.isFree { freeNote(proxy) }
                    if let about, !about.isEmpty { aboutSection(about) }
                    howToGet
                    // Sin sección «Ubicación» (Keyla, 3 Dic 2026).
                    if let v = visit { TouristBring(visit: v) }
                    if let h = visit?.hours, h.count == 7, visit?.alwaysOpen != true { PlaceHoursSection(hours: h) }
                    // Sin «Ve con un guía local» (Keyla, 3 Dic 2026).
                    if !nearby.isEmpty { nearbySection.id("cerca") }
                    // Sin fotos de viajeros y sin poder subir: no se muestra un
                    // título vacío. Con sesión verificada queda para aportar.
                    if Session.isVerified || (gallery?.visits ?? []).contains(where: { $0.coverPhoto != nil }) {
                        communitySection
                    }
                    if let r = visit?.reviewedAt { footer(r) }
                }
                .padding(.horizontal, Spacing.edge)
                .padding(.top, 24)
                .padding(.bottom, 130)
                // El cuerpo sube sobre la foto con esquinas redondeadas, como en el diseño.
                .background(Color.lienzo, in: UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28))
                .padding(.top, -28)
            }
        }
        .tracksScreen(.place)
        .scrollIndicators(.hidden)
        }
        .ignoresSafeArea(edges: .top)
        .background(Color.lienzo.ignoresSafeArea())
        // Volver, guardar y compartir quedan fijos arriba al desplazar, como en la ficha
        // del negocio (Keyla, 2 Dic 2026).
        // El esqueleto va debajo de la barra real: el botón volver no se mueve al cargar (Keyla, 4 Dic 2026).
        .overlay { if !ready && PageCache.tourist[spotId] == nil { PageLoader(tourist: true) { dismiss() } } }
        .overlay(alignment: .top) { topBar }
        // El esqueleto va debajo de la franja de volver deslizando: tapaba el gesto.
        // Ya guardada: nunca se dibuja el esqueleto. Quitarlo al instante durante la
        // animación de entrada dejaba una copia invisible que tapaba el botón volver.
        .edgeSwipeBack { dismiss() }
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .task(id: card.id) { await open() }
        .navigationDestination(item: $community) { r in PlaceCommunityView(route: r) }
        .sheet(item: $sharing) { CompartirSheet(target: $0) }
        .fullScreenCover(item: Binding(get: { viewerIndex.map { PhotoIndex(i: $0) } },
                                       set: { v in presentPhotoViewer { viewerIndex = v?.i } })) { p in
            // El mismo visor de todas las fotos (Keyla, 3 Dic 2026): deslizar de lado,
            // zoom, deslizar hacia abajo cierra y vuelve a la foto grande que se ve.
            PlacePhotoViewer(photos: heroPhotos, inicial: p.i,
                             onShowing: { heroIndex = $0 },
                             sourceFrame: { heroFrames.source("\($0)") },
                             landingChrome: AnyView(topBar))
        }
    }

    private struct PhotoIndex: Identifiable { let i: Int; var id: Int { i } }

    /// Volver, guardar y compartir. El visor dibuja una copia que aparece al aterrizar la foto.
    private var topBar: some View {
            HStack {
            // Blanco como guardar y compartir: el fondo desenfocado puede ser oscuro.
            Button { Haptic.light(); dismiss() } label: {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.verde900).frame(width: 44, height: 44)
                    .background(Color.white, in: Circle())
                    .backHitArea()   // dentro de la etiqueta: así cuenta como parte del botón
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Volver")
            Spacer()
            if Session.isVerified {
                let saved = infoStore.info[spotId]?.savedByMe ?? false
                circleButton(icon: saved ? "bookmark.fill" : "bookmark", label: saved ? "Guardado" : "Guardar") {
                    Haptic.select(); Task { _ = await infoStore.toggleSaved(spotId) }
                }
            }
            Button { sharing = shareTarget } label: {
                Image(systemName: "square.and.arrow.up").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.verde900).frame(width: 44, height: 44)
                    .background(Color.white, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Compartir")
        }
        .padding(.horizontal, Spacing.edge)
        .padding(.top, 4)
            }

    // MARK: Foto grande con volver, guardar y compartir
    private var hero: some View {
        let photos = heroPhotos
        return ZStack(alignment: .top) {
            TabView(selection: $heroIndex) {
                if photos.isEmpty {
                    Color.arena.tag(0)
                } else {
                    ForEach(Array(photos.enumerated()), id: \.offset) { i, url in
                        // Foto entera, con sus proporciones reales, como en la página del negocio (Keyla, 4 Dic 2026).
                        CachedImage(urlString: url) { img in img.resizable().scaledToFit() } placeholder: { Color.arena }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .photoFrame("\(i)", in: heroFrames, fit: true)
                            .padding(.top, 54).padding(.bottom, 28)   // bajo los botones y sobre la hoja que sube 28 pt
                            .background(BlurredPhotoFill(url: url))
                            .contentShape(Rectangle())
                            .onTapGesture { presentPhotoViewer { viewerIndex = i } }
                            .tag(i)
                            .accessibilityLabel("Foto de \(card.name)")
                    }
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 430)

        }
        .overlay(alignment: .bottomTrailing) {
            if photos.count > 1 {
                Text("\(heroIndex + 1) / \(photos.count) fotos")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(.horizontal, 16).padding(.bottom, 44)
            }
        }
    }

    /// «Compartir lugar» (canvas «Compartir · 1–4»).
    private var shareTarget: ShareTarget {
        let cat = card.category ?? ""
        return ShareTarget(kind: .lugar, spotId: spotId, name: card.name,
                           eyebrow: (["LUGAR TURÍSTICO"] + (cat.isEmpty ? [] : [cat.uppercased()])).joined(separator: " · "),
                           subtitle: ([cat.isEmpty ? nil : cat, card.distanceMeters.map { "a \(String(format: "%.1f", Double($0) / 1000)) km" }]
                               .compactMap { $0 }).joined(separator: " · "),
                           coverUrl: heroPhotos.first, tags: cat.isEmpty ? [] : [cat],
                           photoCredit: card.coverAuthorName)
    }

    private func circleButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.verde900).frame(width: 44, height: 44)
                .background(Color.white, in: Circle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(label)
    }

    // MARK: Título
    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("LUGAR TURÍSTICO · \(HomeRowsView.categoryName(card).uppercased())")
                .font(.system(size: 11, weight: .bold)).tracking(1.1).foregroundStyle(Color.terracota600)
            Text(card.name).font(.system(size: 30, weight: .heavy)).tracking(-0.8).foregroundStyle(Color.verde900)
                .accessibilityAddTraits(.isHeader)
            // Como en el diseño: «A 3,1 km de Villa Rica», medido en línea recta desde la
            // Plaza de Villa Rica (no desde el usuario). La plaza misma no lo muestra.
            Text([Self.fromTown(card), "Oxapampa, Pasco"].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 14)).foregroundStyle(Color.inkMuted)
            if visit?.alwaysOpen == true {
                hoursLine(open: true, text: "Abierto todo el día")
            } else if let h = visit?.hours, h.count == 7 {
                let isOpen = PlacePublicInfo.isOpenNow(h)
                hoursLine(open: isOpen, text: Self.statusText(h, open: isOpen))
            }
        }
    }

    static let plaza = CLLocation(latitude: -10.7352237533628, longitude: -75.267688035965)
    static func fromTown(_ c: APIPlaceCard) -> String? {
        guard let la = c.lat, let lo = c.lng else { return "Villa Rica" }
        let m = CLLocation(latitude: la, longitude: lo).distance(from: plaza)
        if m < 300 { return "Villa Rica" }
        let d = m < 1000 ? "\(Int((m / 100).rounded()) * 100) m"
                         : String(format: "%.1f km", m / 1000).replacingOccurrences(of: ".", with: ",")
        return "A \(d) de Villa Rica"
    }

    /// «Abierto hoy · 8:00 a. m. – 5:00 p. m.» como en el diseño.
    private func hoursLine(open: Bool, text: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(open ? Color.success : Color.errorRed).frame(width: 8, height: 8)
            Text(text).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(open ? Color.success : Color.inkMuted)
        }
        .accessibilityElement(children: .combine)
    }

    private static func statusText(_ h: [DayHours], open: Bool) -> String {
        guard let today = h.first(where: { $0.day == PlacePublicInfo.today }) else { return PlacePublicInfo.nowText(h) }
        if open { return "Abierto hoy · \(HoursSummary.time(today.from)) – \(HoursSummary.time(today.to))" }
        return PlacePublicInfo.nowText(h)   // «Cerrado ahora · abre mañana 8:00 a. m.»
    }

    // MARK: Datos clave
    private func factsGrid(_ v: APIClient.VisitInfo) -> some View {
        // (título, valor, ícono SF: no hay uno igual en BuddyIcon)
        let facts: [(String, String, String)] = [
            v.entryFee.map { ("Entrada", $0, "ticket") },
            v.walkMinutes.map { ("Caminata", "\($0) min", "figure.walk") },
            v.difficulty.map { ("Dificultad", APIClient.VisitInfo.label(difficulty: $0), "mountain.2") },
            v.bestTime.map { ("Mejor momento", $0, "sun.max") },
        ].compactMap { $0 }
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
            ForEach(facts, id: \.0) { f in
                HStack(spacing: 10) {
                    Image(systemName: f.2).font(.system(size: 19, weight: .regular))
                        .foregroundStyle(Color.verde900).frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.0).font(.system(size: 12)).foregroundStyle(Color.inkMuted)
                        Text(f.1).font(.system(size: 15, weight: .heavy))
                            .foregroundStyle(f.0 == "Entrada" && v.isFree ? Color.success : Color.verde900)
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

    // Nota verde cuando la entrada es gratis (diseño «Lugar turístico», Keyla 3 Dic 2026),
    // sin el enlace «Ver cuáles».
    private func freeNote(_ proxy: ScrollViewProxy) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.success).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text("Este lugar es gratis y de libre acceso")
                    .font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                    .fixedSize(horizontal: false, vertical: true)
                // Solo si algún negocio de «Cerca de aquí» cobra entrada (p. ej. Laguna el Oconal);
                // «Ver cuáles» baja a esa sección (Keyla, 3 Dic 2026).
                if !nearbyCharging.isEmpty {
                    Text("Algunos negocios de los alrededores cobran su propia entrada. Son opcionales: no tienes que pagarles para llegar aquí.")
                        .font(.system(size: 14)).foregroundStyle(Color.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { withAnimation { proxy.scrollTo("cerca", anchor: .top) } } label: {
                        Text("Ver cuáles").font(.system(size: 14, weight: .semibold)).underline()
                            .foregroundStyle(Color.verde900)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(hex: "E3ECE4"), in: RoundedRectangle(cornerRadius: 16))
    }

    private func sectionTitle(_ title: String, eyebrow: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let eyebrow {
                Text(eyebrow).font(.system(size: 11, weight: .bold)).tracking(1.1).foregroundStyle(Color.terracota600)
            }
            Text(title).font(.system(size: 20, weight: .heavy)).tracking(-0.3).foregroundStyle(Color.verde900)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func aboutSection(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Sobre el lugar")
            Text(text).font(.system(size: 15)).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Cómo llegar, paso a paso
    // El mismo componente que la ficha del negocio (TouristHowToGet), Keyla 5 Dic 2026.
    @ViewBuilder private var howToGet: some View {
        if let v = visit {
            TouristHowToGet(visit: v, placeName: card.name,
                            coordinate: card.lat.flatMap { la in card.lng.map { CLLocationCoordinate2D(latitude: la, longitude: $0) } },
                            mapSymbol: card.category.map { CategoryIcon.symbol(for: $0) } ?? "mappin",
                            reference: infoStore.info[card.id.lowercased()]?.reference ?? infoStore.info[card.id]?.reference,
                            onTransport: transportPlaces.isEmpty && transport == nil ? nil : { showTransport = true },
                            onMap: { showMap = true })
                // La misma lista de transporte que la ficha del negocio (Keyla, 5 Dic 2026).
                .fullScreenCover(isPresented: $showTransport) {
                    TransportListView(placeName: card.name,
                                      businesses: transportPlaces.isEmpty ? [transport].compactMap { $0 } : transportPlaces,
                                      visit: visit)
                }
                // Nuestro mapa, igual que la ficha del negocio (Keyla, 5 Dic 2026).
                .fullScreenCover(isPresented: $showMap) {
                    PlaceFocusMapScreen(card: card, onOpenPage: { showMap = false })
                }
        }
    }

    private func openDirections() {
        guard let la = card.lat, let lo = card.lng else { return }
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: la, longitude: lo)))
        item.name = card.name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
    }

    // MARK: Qué llevar
    private func bringSection(_ v: APIClient.VisitInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Qué llevar")
            if !v.bring.isEmpty { FlowLayoutTags(tags: v.bring, style: .outline) }
            if let note = v.safetyNote {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(hex: "8F4318"))
                    Text(note).font(.system(size: 13)).lineSpacing(2).foregroundStyle(Color(hex: "6E3412"))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(hex: "FBEFE6"), in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    // MARK: Transporte y guía (negocios reales de Buddy)
    private func transportCard(_ t: APIPlaceCard) -> some View {
        NavigationLink(value: t) {
            HStack(spacing: 12) {
                BuddyIcon(name: .transporte, size: 22, color: .verde900)
                VStack(alignment: .leading, spacing: 1) {
                    Text("¿Necesitas transporte?").font(.system(size: 14, weight: .bold)).foregroundStyle(Color.verde900)
                    Text("Ve servicios de transporte en Buddy").font(.system(size: 12)).foregroundStyle(Color.inkMuted)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted)
            }
            .padding(12)
            .background(Color.lienzo, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.pressable)
        .padding(.top, 16)
    }

    private func guideSection(_ g: APIPlaceCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Ve con un guía local", eyebrow: "CONTRATA")
            NavigationLink(value: g) {
                HStack(spacing: 12) {
                    Color.salvia100.frame(width: 52, height: 52)
                        .overlay(CachedImage(urlString: g.coverUrl) { img in img.resizable().scaledToFill() } placeholder: {
                            Image(systemName: "flag").foregroundStyle(Color.verde900) })
                        .clipShape(Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        // Los datos de ejemplo llevan «(ejemplo)» en el nombre; aquí se muestra como etiqueta.
                        let isExample = g.name.localizedCaseInsensitiveContains("(ejemplo)")
                        let shownName = g.name.replacingOccurrences(of: "(ejemplo)", with: "", options: .caseInsensitive)
                            .trimmingCharacters(in: .whitespaces)
                        Text(shownName).font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900).lineLimit(1)
                        HStack(spacing: 6) {
                            Text("Guías").font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                            if isExample {
                                Text("Ejemplo").font(.system(size: 11, weight: .bold)).foregroundStyle(Color(hex: "8A3F14"))
                                    .padding(.horizontal, 8).padding(.vertical, 2)
                                    .background(Color(hex: "FBE7DA"), in: Capsule())
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    Text("Escribir").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 12).frame(height: 34).background(Color.verde900, in: Capsule())
                }
                .padding(12)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
            }
            .buttonStyle(.pressable)
        }
    }

    // MARK: Cerca de aquí
    private var nearbySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Cerca de aquí", eyebrow: "DE PASO")
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(nearby) { n in
                        NavigationLink(value: n) {
                            VStack(alignment: .leading, spacing: 6) {
                                Color.arena.frame(width: 168, height: 110)
                                    .overlay(CachedImage(urlString: n.coverUrl) { img in img.resizable().scaledToFill() } placeholder: { Color.arena })
                                    .clipShape(RoundedRectangle(cornerRadius: 16))
                                Text(n.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.verde900).lineLimit(1)
                                Text([HomeRowsView.categoryName(n), distanceFrom(n)].compactMap { $0 }.joined(separator: " · "))
                                    .font(.system(size: 12)).foregroundStyle(Color.inkMuted).lineLimit(1)
                                // Precio de entrada del negocio, si cobra (Keyla, 3 Dic 2026).
                                if let fee = nearbyCharging[n.id] {
                                    Label(fee, systemImage: "ticket")
                                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(hex: "8A3F14"))
                                        .padding(.horizontal, 8).padding(.vertical, 3)
                                        .background(Color(hex: "FBE7DA"), in: Capsule())
                                }
                            }
                            .frame(width: 168, alignment: .leading)
                        }
                        .buttonStyle(.pressable)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    /// Distancia desde ESTE lugar (no desde el usuario): «de paso».
    private func metersFrom(_ n: APIPlaceCard) -> Double? {
        guard let a = card.lat, let b = card.lng, let c = n.lat, let d = n.lng else { return nil }
        return CLLocation(latitude: a, longitude: b).distance(from: CLLocation(latitude: c, longitude: d))
    }

    private func distanceFrom(_ n: APIPlaceCard) -> String? {
        guard let m = metersFrom(n) else { return nil }
        return m < 1000 ? "\(Int(m.rounded())) m" : String(format: "%.1f km", m / 1000)
    }

    // MARK: Comunidad
    private var communitySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            let posts = (gallery?.visits ?? []).filter { $0.coverPhoto != nil }.count
            HStack(alignment: .lastTextBaseline) {
                sectionTitle("Lo que dicen los viajeros", eyebrow: "COMUNIDAD")
                Spacer()
                if posts > 3 {
                    Button {
                        community = PlaceCommunityRoute(spotId: spotId, placeName: card.name, canUpload: Session.isVerified)
                    } label: { SeeAllPill(title: "Ver \(posts)") }
                    .buttonStyle(.pressable)
                }
            }
            CommunityPhotoRow(visits: gallery?.visits ?? [], spotId: spotId, placeName: card.name, placeCover: card.coverUrl, canUpload: Session.isVerified,
                              onOpen: { community = PlaceCommunityRoute(spotId: spotId, placeName: card.name, canUpload: Session.isVerified) },
                              onUploaded: { gallery = try? await APIClient.shared.fetchSpotGallery(spotId: spotId) }, grid: true)
        }
    }

    private func footer(_ reviewed: String) -> some View {
        Text("Información revisada por Buddy · \(Self.prettyDate(reviewed))")
            .font(.system(size: 12)).foregroundStyle(Color.inkMuted)
    }

    private static func prettyDate(_ iso: String) -> String {
        guard let d = BuddyFormat.isoDay.date(from: iso) else { return iso }
        return BuddyFormat.monthYear.string(from: d)
    }

    // MARK: Acciones y carga
    /// Primera vez: loader hasta tener todo. Después: la última versión al instante y se actualiza en silencio.
    private func open() async {
        let t0 = Date(), cached = PageCache.tourist[spotId] != nil
        if let c = PageCache.tourist[spotId] {
            visit = c.visit; about = c.about; gallery = c.gallery; nearby = c.nearby
            nearbyCharging = c.nearbyCharging; transport = c.transport; guide = c.guide
            ready = true
            await load()
        } else {
            await load()
            await PageLoader.preload(heroPhotos.first)
            withAnimation(.easeOut(duration: 0.2)) { ready = true }
        }
        if !cached, !Task.isCancelled { Telemetry.track(.screenLoaded(.place, ms: Cronometro.ms(desde: t0), fromCache: false)) }
        PageCache.tourist[spotId] = .init(visit: visit, about: about, gallery: gallery, nearby: nearby,
                                          nearbyCharging: nearbyCharging, transport: transport, guide: guide)
    }

    private func load() async {
        let c = await Self.fetch(card)
        // Si una consulta falla (poca señal), se queda lo que ya se mostraba.
        if let x = c.about { about = x }
        if let x = c.visit { visit = x }
        if let x = c.gallery { gallery = x }
        if c.loadedNearby {
            transport = c.data.transport; guide = c.data.guide
            nearby = c.data.nearby; nearbyCharging = c.data.nearbyCharging
        }
        await infoStore.load(spotId)
    }

    /// Carga todo lo de la ficha sin abrirla. Inicio la usa para tener listas las
    /// fichas de la portada: así se abren al instante la primera vez (13 Dic 2026).
    static func prefetch(_ card: APIPlaceCard) async {
        let id = card.id.lowercased()
        guard PageCache.tourist[id] == nil else { return }
        let c = await fetch(card)
        guard c.visit != nil || c.about != nil else { return }   // sin señal: no se guarda nada a medias
        PageCache.tourist[id] = c.data
        await SpotInfoStore.shared.load(id)
    }

    private struct Fetched {
        var data: PageCache.Tourist
        var visit: APIClient.VisitInfo? { data.visit }
        var about: String? { data.about }
        var gallery: APIPlaceGallery? { data.gallery }
        var loadedNearby: Bool
    }

    private static func fetch(_ card: APIPlaceCard) async -> Fetched {
        let spotId = card.id.lowercased()
        func metersFrom(_ n: APIPlaceCard) -> Double? {
            guard let a = card.lat, let b = card.lng, let c = n.lat, let d = n.lng else { return nil }
            return CLLocation(latitude: a, longitude: b).distance(from: CLLocation(latitude: c, longitude: d))
        }
        var out = Fetched(data: .init(visit: nil, about: nil, gallery: nil, nearby: [], nearbyCharging: [:],
                                      transport: nil, guide: nil), loadedNearby: false)
        async let v = try? APIClient.shared.fetchVisitInfo(spotId: spotId)
        async let g = try? APIClient.shared.fetchSpotGallery(spotId: spotId)
        async let near: [APIPlaceCard]? = (card.lat != nil && card.lng != nil)
            ? try? APIClient.shared.fetchPlaceCards(lat: card.lat, lng: card.lng, limit: 12) : nil
        let destPlaces: [APIPlace] = card.destinationId != nil
            ? ((try? await APIClient.shared.fetchPlaces(destinationId: card.destinationId!)) ?? []) : []
        if let me = destPlaces.first(where: { $0.id.lowercased() == spotId }) { out.data.about = me.description }
        out.data.visit = await v
        out.data.gallery = await g
        guard let around = await near else { return out }
        out.loadedNearby = true
        let transportCats = ["Transporte con conductor", "Transporte", "Alquiler de vehículos"]
        out.data.transport = around.first { transportCats.contains(HomeRowsView.categoryName($0)) }
        out.data.guide = around.first { HomeRowsView.categoryName($0) == "Guías y actividades" }
        // Un guía o un transporte sin fotos de viajeros no sale en la lista de arriba:
        // se busca en todos los lugares aprobados del destino (siempre del servidor, sin caché).
        func asCard(_ p: APIPlace) -> APIPlaceCard {
            APIPlaceCard(id: p.id.lowercased(), name: p.name, destinationId: p.destinationId, destinationName: card.destinationName,
                         lat: p.lat, lng: p.lng, distanceMeters: nil,
                         coverUrl: p.coverUrl, coverUrls: p.coverUrl.map { [$0] }, coverPhotos: nil,
                         coverAuthorName: nil, coverAuthorAvatarUrl: nil, category: p.placeCategory?.name,
                         photoCount: p.coverUrl == nil ? 0 : 1, isNew: false, buddyCount: 0, buddies: [])
        }
        if out.data.guide == nil, let g = destPlaces.first(where: { $0.placeCategory?.name == "Guías y actividades" }) { out.data.guide = asCard(g) }
        if out.data.transport == nil, let t = destPlaces.first(where: { transportCats.contains($0.placeCategory?.name ?? "") }) { out.data.transport = asCard(t) }
        let nearby = around
            .filter { $0.id.lowercased() != spotId && !HomeRowsView.touristCategories.contains(HomeRowsView.categoryName($0)) }
            // Negocios «A domicilio» no tienen local: nunca están cerca de un lugar (Keyla, 5 Dic 2026).
            .filter { $0.delivers != true }
            // Solo a 1 km o menos del lugar (Keyla, 1 Dic 2026); sin ninguno, la sección no se muestra.
            .filter { (metersFrom($0) ?? .infinity) <= 1000 }
            .sorted { (metersFrom($0) ?? 0) < (metersFrom($1) ?? 0) }
            .prefix(6).map { $0 }
        out.data.nearby = nearby
        // ¿Cuáles de esos negocios cobran entrada? (consulta en paralelo, máx. 6)
        out.data.nearbyCharging = await withTaskGroup(of: (String, String)?.self) { group in
            for n in nearby {
                group.addTask {
                    let info = try? await APIClient.shared.fetchSpotInfo(spotId: n.id)
                    guard let e = info?.entry, e.charges, let from = e.fromPrice else { return nil }
                    return (n.id, "Entrada " + (e.rates.count > 1 ? "desde " : "") + EntryInfo.money(from))
                }
            }
            var r: [String: String] = [:]
            for await x in group { if let x { r[x.0] = x.1 } }
            return r
        }
        return out
    }
}

