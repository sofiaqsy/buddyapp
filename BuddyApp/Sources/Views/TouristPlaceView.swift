import SwiftUI
import MapKit

// MARK: - Lugar turístico · Ficha completa (Keyla, 1 Dic 2026)
// Tablero «Lugar turístico · Ficha completa» del rediseño. Miradores, naturaleza y
// plaza abren esta página con foto grande en vez del panel del mapa (los negocios
// siguen con su panel). Las secciones sin datos no se muestran.

/// Destino único para abrir un lugar desde cualquier lista: turístico → ficha
/// completa; negocio → mapa con su panel. Así todas las entradas abren lo mismo.
struct PlaceDestination: View {
    let card: APIPlaceCard
    var body: some View {
        if HomeRowsView.touristCategories.contains(HomeRowsView.categoryName(card)) {
            TouristPlaceView(card: card)
        } else {
            PlaceGuideMapSheet(place: card)
        }
    }
}

struct TouristPlaceView: View {
    let card: APIPlaceCard

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var infoStore = SpotInfoStore.shared
    @State private var visit: APIClient.VisitInfo? = nil
    @State private var about: String? = nil
    @State private var gallery: APIPlaceGallery? = nil
    @State private var nearby: [APIPlaceCard] = []
    @State private var heroIndex = 0
    @State private var viewerIndex: Int? = nil

    private var spotId: String { card.id.lowercased() }
    private var heroPhotos: [String] {
        var out: [String] = []
        for u in (card.coverUrls ?? []) + [card.coverUrl].compactMap({ $0 }) + (gallery?.visits.flatMap(\.photos) ?? [])
        where !u.isEmpty && !out.contains(u) { out.append(u) }
        return out
    }
    private var travelerPhotos: [String] { gallery?.visits.flatMap(\.photos) ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                VStack(alignment: .leading, spacing: 28) {
                    titleBlock
                    if let v = visit, v.hasFacts { factsGrid(v) }
                    if let about, !about.isEmpty { aboutSection(about) }
                    howToGet
                    if let v = visit, !v.bring.isEmpty || v.safetyNote != nil { bringSection(v) }
                    if !nearby.isEmpty { nearbySection }
                    communitySection
                    if let r = visit?.reviewedAt { footer(r) }
                }
                .padding(.horizontal, Spacing.edge)
                .padding(.top, 20)
                .padding(.bottom, 130)
            }
        }
        .scrollIndicators(.hidden)
        .ignoresSafeArea(edges: .top)
        .background(Color.white.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task(id: card.id) { await load() }
        .fullScreenCover(item: Binding(get: { viewerIndex.map { PhotoIndex(i: $0) } },
                                       set: { viewerIndex = $0?.i })) { p in
            SimplePhotoViewer(urls: heroPhotos, start: p.i)
        }
    }

    private struct PhotoIndex: Identifiable { let i: Int; var id: Int { i } }

    // MARK: Foto grande con volver, guardar y compartir
    private var hero: some View {
        let photos = heroPhotos
        return ZStack(alignment: .top) {
            TabView(selection: $heroIndex) {
                if photos.isEmpty {
                    Color.arena.tag(0)
                } else {
                    ForEach(Array(photos.enumerated()), id: \.offset) { i, url in
                        Color.arena
                            .overlay(CachedImage(urlString: url) { img in img.resizable().scaledToFill() } placeholder: { Color.arena })
                            .clipped()
                            .contentShape(Rectangle())
                            .onTapGesture { viewerIndex = i }
                            .tag(i)
                            .accessibilityLabel("Foto de \(card.name)")
                    }
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 360)

            HStack {
                circleButton(icon: "chevron.left", label: "Volver") { dismiss() }
                Spacer()
                if Session.isVerified {
                    let saved = infoStore.info[spotId]?.savedByMe ?? false
                    circleButton(icon: saved ? "bookmark.fill" : "bookmark", label: saved ? "Guardado" : "Guardar") {
                        Haptic.select(); Task { _ = await infoStore.toggleSaved(spotId) }
                    }
                }
                ShareLink(item: shareText) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.verde900).frame(width: 44, height: 44)
                        .background(Color.white, in: Circle())
                }
                .accessibilityLabel("Compartir")
            }
            .padding(.horizontal, Spacing.edge)
            .padding(.top, 60)
        }
        .overlay(alignment: .bottomTrailing) {
            if photos.count > 1 {
                Text("\(heroIndex + 1) / \(photos.count) fotos")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(14)
            }
        }
    }

    private var shareText: String {
        "\(card.name) en Villa Rica" + (card.lat.flatMap { la in card.lng.map { "https://maps.google.com/?q=\(la),\($0)" } }.map { ": \($0)" } ?? "")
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
            Text(card.name).font(.system(size: 28, weight: .bold)).foregroundStyle(Color.verde900)
                .accessibilityAddTraits(.isHeader)
            if let d = HomePlaceCard.realDistance(card) {
                Text("\(d) · Villa Rica, Oxapampa, Pasco").font(.system(size: 14)).foregroundStyle(Color.inkMuted)
            } else {
                Text("Villa Rica, Oxapampa, Pasco").font(.system(size: 14)).foregroundStyle(Color.inkMuted)
            }
            if visit?.alwaysOpen == true {
                hoursLine(open: true, text: "Abierto todo el día")
            } else if let h = visit?.hours, h.count == 7 {
                let isOpen = PlacePublicInfo.isOpenNow(h)
                hoursLine(open: isOpen, text: Self.statusText(h, open: isOpen))
            }
            Button(action: openDirections) {
                HStack(spacing: 8) {
                    BuddyIcon(name: .comoLlegar, size: 18, color: .white, duotone: false)
                    Text("Cómo llegar").font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(.white).padding(.horizontal, 20).frame(height: 48)
                .background(Color.verde900, in: Capsule())
            }
            .buttonStyle(.pressable)
            .padding(.top, 6)
        }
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
        let facts: [(String, String)] = [
            v.entryFee.map { ("Entrada", $0) },
            v.walkMinutes.map { ("Caminata", "\($0) min") },
            v.difficulty.map { ("Dificultad", APIClient.VisitInfo.label(difficulty: $0)) },
            v.bestTime.map { ("Mejor momento", $0) },
        ].compactMap { $0 }
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
            ForEach(facts, id: \.0) { f in
                VStack(alignment: .leading, spacing: 4) {
                    Text(f.0).font(.system(size: 12)).foregroundStyle(Color.inkMuted)
                    Text(f.1).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.verde900)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.hueso, in: RoundedRectangle(cornerRadius: 14))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func sectionTitle(_ title: String, eyebrow: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let eyebrow {
                Text(eyebrow).font(.system(size: 11, weight: .bold)).tracking(1.1).foregroundStyle(Color.terracota600)
            }
            Text(title).font(.system(size: 20, weight: .bold)).foregroundStyle(Color.verde900)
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
    @ViewBuilder private var howToGet: some View {
        let steps = visit?.steps ?? []
        if !steps.isEmpty || visit?.hasSignal != nil {
            VStack(alignment: .leading, spacing: 14) {
                sectionTitle("Cómo llegar", eyebrow: "PASO A PASO")
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                        HStack(alignment: .top, spacing: 12) {
                            Text("\(i + 1)").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 28, height: 28).background(Color.verde900, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.verde900)
                                if let d = s.detail {
                                    Text(d).font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    HStack(alignment: .top, spacing: 12) {
                        BuddyIcon(name: .distancia, size: 20, color: .terracota600, duotone: false)
                            .frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(card.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.verde900)
                            if let sig = visit?.hasSignal {
                                Text(sig ? "Hay señal de celular" : "No hay señal de celular")
                                    .font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                            }
                        }
                    }
                }
                .padding(16)
                .background(Color.hueso, in: RoundedRectangle(cornerRadius: 18))
            }
        }
    }

    // MARK: Qué llevar
    private func bringSection(_ v: APIClient.VisitInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Qué llevar")
            if !v.bring.isEmpty { FlowLayoutTags(tags: v.bring, style: .outline) }
            if let note = v.safetyNote {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.terracota600)
                    Text(note).font(.system(size: 14)).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.terracota50, in: RoundedRectangle(cornerRadius: 14))
            }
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
                                Color.arena.frame(width: 150, height: 110)
                                    .overlay(CachedImage(urlString: n.coverUrl) { img in img.resizable().scaledToFill() } placeholder: { Color.arena })
                                    .clipShape(RoundedRectangle(cornerRadius: 14))
                                Text(n.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.verde900).lineLimit(1)
                                Text([HomeRowsView.categoryName(n), distanceFrom(n)].compactMap { $0 }.joined(separator: " · "))
                                    .font(.system(size: 12)).foregroundStyle(Color.inkMuted).lineLimit(1)
                            }
                            .frame(width: 150, alignment: .leading)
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
            sectionTitle("Fotos de viajeros", eyebrow: "COMUNIDAD")
            if !travelerPhotos.isEmpty {
                let side = (UIScreen.main.bounds.width - Spacing.edge * 2 - 16) / 3
                HStack(spacing: 8) {
                    ForEach(Array(travelerPhotos.prefix(3).enumerated()), id: \.offset) { i, url in
                        Button { viewerIndex = heroPhotos.firstIndex(of: url) ?? 0 } label: {
                            Color.arena.frame(width: side, height: side)
                                .overlay(CachedImage(urlString: url) { img in img.resizable().scaledToFill() } placeholder: { Color.arena })
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay {
                                    if i == 2 && travelerPhotos.count > 3 {
                                        RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.45))
                                        Text("+\(travelerPhotos.count - 3)").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if Session.isVerified {
                TravelerPhotoUploadCard(spotId: spotId, placeName: card.name) {
                    gallery = try? await APIClient.shared.fetchSpotGallery(spotId: spotId)
                }
            }
        }
    }

    private func footer(_ reviewed: String) -> some View {
        Text("Información revisada por Buddy · \(Self.prettyDate(reviewed))")
            .font(.system(size: 12)).foregroundStyle(Color.inkMuted)
    }

    private static func prettyDate(_ iso: String) -> String {
        let p = DateFormatter(); p.dateFormat = "yyyy-MM-dd"
        guard let d = p.date(from: iso) else { return iso }
        let f = DateFormatter(); f.locale = Locale(identifier: "es_PE"); f.dateFormat = "MMMM yyyy"
        return f.string(from: d)
    }

    // MARK: Acciones y carga
    private func openDirections() {
        guard let la = card.lat, let lo = card.lng else { return }
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: la, longitude: lo)))
        item.name = card.name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
    }

    private func load() async {
        async let v = try? APIClient.shared.fetchVisitInfo(spotId: spotId)
        async let g = try? APIClient.shared.fetchSpotGallery(spotId: spotId)
        async let near: [APIPlaceCard]? = (card.lat != nil && card.lng != nil)
            ? try? APIClient.shared.fetchPlaceCards(lat: card.lat, lng: card.lng, limit: 12) : nil
        if let destId = card.destinationId, let all = try? await APIClient.shared.fetchPlaces(destinationId: destId),
           let me = all.first(where: { $0.id.lowercased() == spotId }) {
            about = me.description
        }
        visit = await v ?? nil
        gallery = await g ?? nil
        nearby = (await near ?? [])
            .filter { $0.id.lowercased() != spotId && !HomeRowsView.touristCategories.contains(HomeRowsView.categoryName($0)) }
            // Solo a 1 km o menos del lugar (Keyla, 1 Dic 2026); sin ninguno, la sección no se muestra.
            .filter { (metersFrom($0) ?? .infinity) <= 1000 }
            .sorted { (metersFrom($0) ?? 0) < (metersFrom($1) ?? 0) }
            .prefix(6).map { $0 }
        await infoStore.load(spotId)
    }
}

/// Visor simple de fotos a pantalla completa (deslizar entre fotos, X para cerrar).
struct SimplePhotoViewer: View {
    let urls: [String]
    @State var start: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            TabView(selection: $start) {
                ForEach(Array(urls.enumerated()), id: \.offset) { i, url in
                    CachedImage(urlString: url) { img in img.resizable().scaledToFit() } placeholder: { ProgressView().tint(.white) }
                        .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: urls.count > 1 ? .automatic : .never))
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(Color.white.opacity(0.18), in: Circle())
            }
            .accessibilityLabel("Cerrar")
            .padding(.trailing, Spacing.edge).padding(.top, 8)
        }
    }

    init(urls: [String], start: Int) { self.urls = urls; _start = State(initialValue: start) }
}
