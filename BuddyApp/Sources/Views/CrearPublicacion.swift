import SwiftUI
import CoreLocation

// MARK: - Crear publicación · 3. Detalles y publicar (tablero «CrearPublicar», Keyla 1 Dic 2026)
// Texto (300), «¿Dónde fue?» obligatorio (desde tu ubicación, «Cambiar»), «Etiqueta un
// lugar» opcional (cerca de ti + búsqueda), «Guardar borrador» y «Publicar».
// Crea el viaje con la misma llamada que el formulario anterior (createJourney).

struct CrearPublicarView: View {
    let previewPhotos: [UIImage]
    let onBack: () -> Void
    let onSaveDraft: () -> Void
    let onCreated: (APIJourney) -> Void

    @State private var caption = ""
    @FocusState private var captionFocused: Bool

    // ¿Dónde fue?
    @State private var cityName: String? = nil
    @State private var destinationId: String? = nil
    @State private var pickedPlace: APIPlaceResult? = nil
    @State private var resolvingCity = true
    @State private var changingCity = false
    @State private var cityQuery = ""
    @State private var cityResults: [APIPlaceResult] = []
    @State private var citySearch: Task<Void, Never>? = nil

    // Etiqueta un lugar
    @State private var nearby: [APINearbySpot] = []
    @State private var spotQuery = ""
    @State private var spotResults: [APINearbySpot] = []
    @State private var spotSearch: Task<Void, Never>? = nil
    @State private var selected: [String: APINearbySpot] = [:]

    @State private var publishing = false
    @State private var errorText: String? = nil

    private static let maxCaption = 300
    /// Igual que Inicio: el fix estable, el último, o el que el sistema ya
    /// conoce (hasta 10 min). Sin la última opción, al abrir desde Yo todavía
    /// no había fix y «¿Dónde fue?» quedaba vacío (Keyla, 2 Dic 2026).
    private var here: CLLocation? {
        guard let ls = LocationService.current else { return nil }
        return ls.stableLocation ?? ls.userLocation ?? ls.ubicacionConocida(maxEdad: 600)
    }

    /// Espera el primer fix hasta ~5 s si el permiso está dado.
    private func waitForHere() async -> CLLocation? {
        for _ in 0..<20 {
            if let here { return here }
            guard let ls = LocationService.current,
                  [.authorizedWhenInUse, .authorizedAlways].contains(ls.authorizationStatus) else { return nil }
            ls.startTracking()
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return here
    }
    private var hasCity: Bool { destinationId != nil || pickedPlace != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                captionCard
                citySection
                spotSection
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
        }
        .tracksScreen(.publishPost)
        .scrollDismissesKeyboard(.interactively)
        .background(Color.lienzo.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) { bottomBar }
        .toolbar(.hidden, for: .navigationBar)
        .task { await resolveCity() }
        .task { await loadNearby() }
    }

    // MARK: Encabezado y texto

    private var header: some View {
        HStack(spacing: 12) {
            Button { Haptic.light(); onBack() } label: {
                Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.verde900)
                    .frame(width: 44, height: 44).background(Color.white, in: Circle()).backHitArea()
            }
            .accessibilityLabel("Volver a editar")
            VStack(alignment: .leading, spacing: 0) {
                Text("PASO 3 DE 3").font(.system(size: 11, weight: .bold)).tracking(1.2).foregroundStyle(Color.terracota600)
                Text("Nueva publicación").font(.system(size: 24, weight: .heavy)).tracking(-0.5).foregroundStyle(Color.verde900)
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }

    private var captionCard: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                if let first = previewPhotos.first {
                    Image(uiImage: first).resizable().scaledToFill()
                } else { Color.paleSage }
            }
            .frame(width: 84, height: 112).clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .bottomTrailing) {
                if previewPhotos.count > 1 {
                    Text("1/\(previewPhotos.count)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 7).frame(height: 22).background(.black.opacity(0.65), in: Capsule()).padding(6)
                }
            }
            .accessibilityLabel("Portada de la publicación")
            VStack(alignment: .trailing, spacing: 4) {
                TextField("Escribe algo sobre tus fotos…", text: $caption, axis: .vertical)
                    .lineLimit(4...6).font(.system(size: 15)).foregroundStyle(Color.verde900)
                    .focused($captionFocused)
                    .onChange(of: caption) { _, t in if t.count > Self.maxCaption { caption = String(t.prefix(Self.maxCaption)) } }
                Spacer(minLength: 0)
                Text("\(caption.count)/\(Self.maxCaption)").font(.system(size: 12)).foregroundStyle(Color.inkMuted)
            }
        }
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
    }

    // MARK: ¿Dónde fue?

    private var citySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("¿Dónde fue?").font(.system(size: 17, weight: .heavy)).foregroundStyle(Color.verde900)
                Spacer()
                Text("Obligatorio").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.terracota600)
            }
            if changingCity || (!resolvingCity && !hasCity) {
                VStack(alignment: .leading, spacing: 8) {
                    SearchPill(text: $cityQuery, placeholder: "Busca la ciudad o el pueblo")
                        .onChange(of: cityQuery) { _, q in searchCity(q) }
                    ForEach(cityResults, id: \.id) { r in
                        Button { pickCity(r) } label: {
                            HStack(spacing: 10) {
                                LocationPin(size: 16)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(r.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.verde900)
                                    if let s = r.subtitle, !s.isEmpty { Text(s).font(.system(size: 12)).foregroundStyle(Color.inkMuted).lineLimit(1) }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Button { changingCity = true } label: {
                    HStack(spacing: 12) {
                        LocationPin(size: 18)
                            .frame(width: 40, height: 40).background(Color.salvia100, in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(resolvingCity ? "Buscando dónde estás…" : (cityName ?? ""))
                                .font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                            // Solo dice «tu ubicación» si de ahí salió; si la eligió en la
                            // búsqueda, muestra su región y país (Keyla, 2 Dic 2026).
                            Text(pickedPlace.map { $0.subtitle?.isEmpty == false ? $0.subtitle! : "Elegido por ti" } ?? "Lo tomamos de tu ubicación")
                                .font(.system(size: 12)).foregroundStyle(Color.inkMuted)
                        }
                        Spacer()
                        Text("Cambiar").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.verde900)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.verde900, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .disabled(resolvingCity)
            }
        }
    }

    // MARK: Etiqueta un lugar

    private var spotList: [APINearbySpot] {
        let base = spotQuery.trimmingCharacters(in: .whitespaces).isEmpty ? nearby : spotResults
        // Lo elegido siempre a la vista, primero.
        let chosen = selected.values.filter { s in !base.contains { $0.id == s.id } }
        return Array(chosen) + base
    }

    private var spotSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Etiqueta un lugar").font(.system(size: 17, weight: .heavy)).foregroundStyle(Color.verde900)
                Spacer()
                Text("Opcional").font(.system(size: 12)).foregroundStyle(Color.inkMuted)
            }
            Text("Un negocio o lugar turístico. Así otros viajeros pueden encontrarlo.")
                .font(.system(size: 13)).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            SearchPill(text: $spotQuery, placeholder: cityName.map { "Buscar en \($0)" } ?? "Buscar un lugar")
                .onChange(of: spotQuery) { _, q in searchSpots(q) }
            if spotQuery.isEmpty, !nearby.isEmpty {
                Text("Cerca de ti").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.inkMuted)
            }
            VStack(spacing: 8) {
                ForEach(spotList.prefix(8), id: \.id) { s in spotRow(s) }
            }
        }
    }

    private func spotRow(_ s: APINearbySpot) -> some View {
        let on = selected[s.id] != nil
        return Button {
            Haptic.select()
            if on { selected[s.id] = nil } else { selected[s.id] = s }
        } label: {
            HStack(spacing: 12) {
                CachedImage(urlString: s.coverUrl) { img in img.resizable().scaledToFill() }
                    placeholder: { Color.paleSage }
                    .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.name).font(.system(size: 14, weight: .bold)).foregroundStyle(Color.verde900).lineLimit(1)
                    let dist = s.distanceMeters.map { $0 < 1000 ? "\($0) m" : String(format: "%.1f km", Double($0) / 1000) }
                    if let d = dist ?? s.destination?.name {
                        Text(d).font(.system(size: 12)).foregroundStyle(Color.inkMuted)
                    }
                }
                Spacer()
                ZStack {
                    if on {
                        Circle().fill(Color.verde900)
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(.white)
                    } else {
                        Circle().strokeBorder(Color.bordeChip, lineWidth: 2)
                    }
                }
                .frame(width: 24, height: 24)
            }
            .padding(.leading, 8).padding(.trailing, 12).padding(.vertical, 8)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(on ? Color.verde900 : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Barra inferior

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if let errorText { Text(errorText).font(.system(size: 12)).foregroundStyle(Color.errorRed).multilineTextAlignment(.center) }
            else if !hasCity && !resolvingCity { Text("Elige dónde fue para publicar.").font(.system(size: 12)).foregroundStyle(Color.inkMuted) }
            HStack(spacing: 10) {
                Button { Haptic.light(); onSaveDraft() } label: {
                    Text("Guardar borrador").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity).frame(height: 52)
                        .overlay(Capsule().strokeBorder(Color.verde900, lineWidth: 1))
                }
                .buttonStyle(.plain)
                Button { Task { await publish() } } label: {
                    HStack(spacing: 8) {
                        if publishing { ProgressView().tint(.white) } else { Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold)) }
                        Text("Publicar").font(.system(size: 16, weight: .bold))
                    }
                    .foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 52)
                    .background(hasCity && !publishing ? Color.verde900 : Color.inkMuted.opacity(0.4), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!hasCity || publishing)
            }
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24)
                .fill(Color.white)
                .shadow(color: .black.opacity(0.06), radius: 8, y: -4)
                .ignoresSafeArea(edges: .bottom)
        }
    }

    // MARK: Datos

    private func resolveCity() async {
        defer { resolvingCity = false }
        guard let here = await waitForHere() else { dlog("📍 [CrearPublicacion] sin ubicación: el viajero elige la ciudad"); return }
        if let r = try? await APIClient.shared.resolveLocation(lat: here.coordinate.latitude, lng: here.coordinate.longitude) {
            destinationId = r.destinationId
            cityName = r.destinationName
        }
    }

    private func loadNearby() async {
        guard let here = await waitForHere() else { return }
        let list = (try? await APIClient.shared.fetchNearbySpots(lat: here.coordinate.latitude, lng: here.coordinate.longitude, radius: 1500)) ?? []
        nearby = Array(list.prefix(5))
    }

    private func searchCity(_ q: String) {
        citySearch?.cancel()
        let t = q.trimmingCharacters(in: .whitespaces)
        guard t.count >= 2 else { cityResults = []; return }
        citySearch = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let r = (try? await APIClient.shared.searchPlaces(query: t)) ?? []
            if !Task.isCancelled { cityResults = Array(r.prefix(6)) }
        }
    }

    private func pickCity(_ r: APIPlaceResult) {
        Haptic.select()
        pickedPlace = r
        destinationId = r.source == "destination" ? r.id : nil
        cityName = r.title
        changingCity = false
        cityQuery = ""; cityResults = []
    }

    private func searchSpots(_ q: String) {
        spotSearch?.cancel()
        let t = q.trimmingCharacters(in: .whitespaces)
        guard t.count >= 2 else { spotResults = []; return }
        spotSearch = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let local = nearby.filter { $0.name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                .contains(t.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)) }
            let remote = (try? await APIClient.shared.searchCuratedSpots(query: t, lat: here?.coordinate.latitude, lng: here?.coordinate.longitude)) ?? []
            if !Task.isCancelled { spotResults = local + remote.filter { r in !local.contains { $0.id == r.id } } }
        }
    }

    /// Mismo envío que el formulario anterior: destino, o lugar de la búsqueda, o coordenadas.
    private func publish() async {
        guard hasCity else { return }
        var destId = destinationId
        var placeId: String? = nil, osmId: String? = nil, lat: Double? = nil, lng: Double? = nil
        if let p = pickedPlace {
            switch p.source {
            case "place": placeId = p.id
            case "destination": destId = destId ?? p.id
            default:
                lat = p.lat; lng = p.lng
                if p.id.hasPrefix("N") || p.id.hasPrefix("W") || p.id.hasPrefix("R") { osmId = p.id }
            }
        }
        publishing = true; errorText = nil
        defer { publishing = false }
        do {
            let j = try await APIClient.shared.createJourney(
                destinationId: destId, placeId: placeId,
                spotIds: Array(selected.keys), spotLabels: [],
                osmId: osmId, lat: lat, lng: lng,
                description: caption.trimmingCharacters(in: .whitespacesAndNewlines),
                arrivalAt: nil, knowsHowToGet: nil, hasLodging: nil)
            Haptic.success()
            onCreated(j)
        } catch {
            errorText = "No pudimos publicar. Revisa tu conexión e intenta de nuevo."
        }
    }
}

/// Buscador en píldora blanca (Conexiones, Guardados, Crear publicación).
struct SearchPill: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(Color.inkMuted)
            TextField(placeholder, text: $text).font(.system(size: 15)).foregroundStyle(Color.verde900)
                .autocorrectionDisabled().submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.inkMuted) }
                    .accessibilityLabel("Borrar búsqueda")
            }
        }
        .padding(.horizontal, 16).frame(height: 48)
        .background(Color.white, in: Capsule())
    }
}

// MARK: - Crear publicación · 2a. ¿Cómo usar esta foto? (tablero «CrearAgregarFoto», Keyla 1 Dic 2026)

/// Qué hace el editor con las fotos que llegan de la cámara o la galería.
enum AddMode { case newPages, ask, background }

struct PendingPhotos: Identifiable {
    let id = UUID()
    let images: [UIImage]
}

struct UsarFotoSheet: View {
    enum Choice: CaseIterable { case sticker, background, framed, newPage }

    let images: [UIImage]
    let pageNumber: Int
    let nextPageNumber: Int
    let onPick: (Choice) -> Void
    @State private var choice: Choice = .sticker

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Capsule().fill(Color(red: 0.85, green: 0.85, blue: 0.82)).frame(width: 40, height: 5)
                .frame(maxWidth: .infinity)
            HStack(spacing: 12) {
                if let first = images.first {
                    Image(uiImage: first).resizable().scaledToFill()
                        .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel("Foto elegida")
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(images.count > 1 ? "\(images.count) FOTOS ELEGIDAS" : "FOTO ELEGIDA")
                        .font(.system(size: 11, weight: .bold)).tracking(1.2).foregroundStyle(Color.terracota600)
                    Text(images.count > 1 ? "¿Cómo quieres usarlas?" : "¿Cómo quieres usarla?")
                        .font(.system(size: 20, weight: .heavy)).foregroundStyle(Color.verde900)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            VStack(spacing: 8) {
                option(.sticker, icon: "scissors", title: "Recortar como sticker", isNew: true,
                       detail: "Quitamos el fondo y queda solo la figura")
                option(.background, icon: "photo", title: "Usar como fondo",
                       detail: "Reemplaza el fondo de esta página")
                option(.framed, icon: "photo.on.rectangle", title: "Pegar encima con marco",
                       detail: "Como una foto impresa sobre el fondo")
                option(.newPage, icon: "doc.on.doc", title: "Nueva página",
                       detail: "La foto va sola, en la página \(nextPageNumber)")
            }
            Button { onPick(choice) } label: {
                Text(choice == .newPage ? "Agregar como página \(nextPageNumber)" : "Agregar a la página \(pageNumber)")
                    .font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(Color.verde900, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 20)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.white)
    }

    private func option(_ c: Choice, icon: String, title: String, isNew: Bool = false, detail: String) -> some View {
        let on = choice == c
        return Button { choice = c } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 20, weight: .medium))
                    .foregroundStyle(on ? .white : Color.verde900)
                    .frame(width: 44, height: 44)
                    .background(on ? Color.verde900 : Color(red: 0.87, green: 0.9, blue: 0.86), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                        if isNew {
                            Text("NUEVO").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                                .padding(.horizontal, 7).frame(height: 20)
                                .background(Color(red: 0.91, green: 0.54, blue: 0.31), in: Capsule())
                        }
                    }
                    Text(detail).font(.system(size: 12)).foregroundStyle(Color(red: 0.33, green: 0.38, blue: 0.35))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(Color.lienzo, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(on ? Color.verde900 : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}
