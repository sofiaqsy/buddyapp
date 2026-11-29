import SwiftUI
import CoreLocation

// MARK: – REGISTER TRIP SCREEN

struct RegisterTripView: View {
    var onJourneyCreated: (APIJourney) -> Void = { _ in }
    /// Al publicar un borrador se usa este mismo formulario (Keyla, 28 Nov 2026).
    var heading: String = "Nuevo trip"
    var submitTitle: String = "Crear trip"
    /// Pre-visualización al publicar: fotos del trip y volver a editarlas.
    var previewPhotos: [UIImage] = []
    var onEditPhotos: (() -> Void)? = nil
    /// Mismas URLs en cada apertura: no se llena la caché de copias.
    @State private var previewToken = UUID().uuidString
    @State private var previewJourney: APIJourney? = nil
    /// Zoom nativo desde la tarjeta, como en Comunidad (Keyla, 28 Nov 2026):
    /// al cerrar, la foto vuelve a su tarjeta en vez de bajar.
    @Namespace private var previewZoom
    @State private var previewIndex = 0
    @State private var me: APIUser? = nil
    private var isPublishMode: Bool { heading != "Nuevo trip" }
    /// Al publicar (Keyla, 28 Nov 2026): sitio exacto y descripción, opcionales.
    @State private var spots: [APIPlace] = []
    @State private var spotsForDestination: String? = nil
    @State private var selectedSpotIds: [String] = []
    @State private var customSpotLabels: [String] = []
    @State private var spotQuery = ""
    @FocusState private var spotFieldFocused: Bool
    @State private var descriptionText = ""
    @FocusState private var descriptionFocused: Bool
    @EnvironmentObject private var locationService: LocationService

    @EnvironmentObject var routeStore: RouteStore

    @State private var searchText        = ""
    @State private var selectedDest: APIDestination? = nil      // chip popular seleccionado
    @State private var selectedPlace: APIPlaceResult? = nil     // resultado de search seleccionado
    @State private var popularDests: [APIDestination] = []      // carga inicial (chips vacíos)
    @State private var searchResults: [APIPlaceResult] = []     // resultados live del API
    @State private var lastValidResults: [APIPlaceResult] = [] // último batch no vacío
    @State private var isSearching       = false
    @State private var searchTask: Task<Void, Never>? = nil
    @State private var placeContext: APIPlaceContext? = nil
    @State private var isLoadingContext  = false
    @State private var contextTask: Task<Void, Never>? = nil
    @State private var selectedDate: Date  = Date()
    @State private var quickOption: QuickOption? = .here
    @State private var showDatePicker = false
    @State private var isCreating = false
    @State private var createdJourney: APIJourney? = nil
    @State private var showCreateError = false
    @State private var knowsHowToGet = true
    @State private var hasLodging = true
    @State private var popularDestsLoadFailed = false
    /// Destino resuelto por GPS al abrir el formulario. Prellena el campo para
    /// que "Ya estoy aquí" no obligue a buscar el sitio donde el usuario ya está.
    @State private var prefilledDestinationId: String? = nil

    enum QuickOption { case here, today, tomorrow }

    private var showPlanningQuestions: Bool { quickOption != .here }

    private var canCreate: Bool { selectedDest != nil || selectedPlace != nil || prefilledDestinationId != nil }

    var body: some View {
        ScrollViewReader { scrollProxy in
        ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {

                        if isPublishMode {
                            publishHeader
                        } else {
                        // Cabecera como "Tus trips" (Inicio es la base).
                        VStack(alignment: .leading, spacing: 2) {
                            Text(heading)
                                .font(.system(.largeTitle).weight(.bold))
                                .foregroundStyle(Color.brand)
                        }
                        .padding(.horizontal, Spacing.edge)
                        .padding(.top, Spacing.sm)
                        .padding(.bottom, Spacing.lg)
                        }

                        // ── Destination ─────────────────────────
                        sectionLabel(heading == "Nuevo trip" ? "¿Dónde estás?" : "Destino", icon: "mappin.and.ellipse")

                        // Search field
                        HStack(spacing: Spacing.sm) {
                            if isSearching && searchText != prefilledDestinationName {
                                ProgressView().scaleEffect(0.7)
                            } else {
                                Image(systemName: "magnifyingglass")
                                    .foregroundStyle(Color.inkMuted)
                                    .font(.system(size: 15))
                            }
                            TextField("¿A dónde vas?", text: $searchText)
                                .font(BT.callout)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .onChange(of: searchText) { _, newValue in
                                    if let sel = selectedDest,  sel.name  != newValue { selectedDest  = nil }
                                    if let sel = selectedPlace, sel.title != newValue { selectedPlace = nil }
                                    if prefilledDestinationId != nil, newValue != prefilledDestinationName {
                                        prefilledDestinationId = nil
                                    }
                                    triggerSearch(query: newValue)
                                }
                            if !searchText.isEmpty {
                                Button {
                                    searchText       = ""
                                    selectedDest     = nil
                                    selectedPlace    = nil
                                    prefilledDestinationId = nil
                                    searchResults    = []
                                    lastValidResults = []
                                    placeContext     = nil
                                    searchTask?.cancel()
                                    contextTask?.cancel()
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(Color.inkMuted)
                                        .font(.system(size: 17))
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.pressable)
                            }
                        }
                        .padding(.leading, Spacing.md)
                        .frame(minHeight: 50)
                        .background(Color.surface, in: Capsule())
                        .cardShadow()
                        .padding(.horizontal, Spacing.edge)

                        // Chips de destinos populares: skeleton → datos o retry
                        if popularDests.isEmpty && searchText.isEmpty {
                            if popularDestsLoadFailed {
                                Button {
                                    popularDestsLoadFailed = false
                                    Task {
                                        do {
                                            popularDests = try await APIClient.shared.fetchDestinations()
                                        } catch {
                                            dlog("❌ [RegisterTrip] retry fetchDestinations: \(error)")
                                            popularDestsLoadFailed = true
                                        }
                                    }
                                } label: {
                                    Label("Reintentar destinos populares", systemImage: "arrow.clockwise")
                                        .font(BT.caption1)
                                        .foregroundStyle(Color.inkMuted)
                                }
                                .buttonStyle(.plain)
                                .padding(.horizontal, Spacing.edge)
                                .padding(.top, Spacing.lg)
                            } else {
                                HStack(spacing: 8) {
                                    SkeletonBox(cornerRadius: 20).frame(width: 110, height: 38)
                                    SkeletonBox(cornerRadius: 20).frame(width: 90, height: 38)
                                    SkeletonBox(cornerRadius: 20).frame(width: 120, height: 38)
                                }
                                .padding(.horizontal, Spacing.edge)
                                .padding(.top, Spacing.lg)
                                .skeletonPulse()
                            }
                        }

                        // ── Resultados de búsqueda en vivo ──────────
                        let hasTyped = !searchText.trimmingCharacters(in: .whitespaces).isEmpty
                        let nothingSelected = selectedDest == nil && selectedPlace == nil && prefilledDestinationId == nil

                        if hasTyped && nothingSelected {
                            if !isSearching && searchResults.isEmpty {
                                HStack(spacing: Spacing.sm) {
                                    Image(systemName: "mappin.slash")
                                        .foregroundStyle(Color.inkMuted)
                                        .font(.system(size: 15))
                                    Text("Sin resultados para \"\(searchText)\"")
                                        .font(BT.callout)
                                        .foregroundStyle(Color.inkMuted)
                                }
                                .padding(.horizontal, Spacing.edge)
                                .padding(.top, Spacing.lg)
                            } else if !searchResults.isEmpty {
                                VStack(spacing: 0) {
                                    ForEach(Array(searchResults.prefix(8).enumerated()), id: \.element.id) { idx, place in
                                        if idx > 0 { Divider().padding(.horizontal, Spacing.md) }
                                        Button {
                                            Haptic.select()
                                            withAnimation(.spring(response: 0.25)) {
                                                selectedPlace = place
                                                selectedDest  = nil
                                                searchText    = place.title
                                            }
                                            fetchContext(id: place.id, source: place.source)
                                            UIApplication.shared.sendAction(
                                                #selector(UIResponder.resignFirstResponder),
                                                to: nil, from: nil, for: nil)
                                        } label: {
                                            HStack(spacing: Spacing.sm) {
                                                LocationPin(size: 16)
                                                    .font(.system(size: 14, weight: .semibold))
                                                    .foregroundStyle(Color.brand)
                                                    .frame(width: 34, height: 34)
                                                    .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 10))
                                                VStack(alignment: .leading, spacing: 1) {
                                                    Text(place.title)
                                                        .font(BT.callout)
                                                        .foregroundStyle(Color.ink)
                                                    if let sub = place.subtitle, !sub.isEmpty {
                                                        Text(sub)
                                                            .font(BT.caption1)
                                                            .foregroundStyle(Color.inkMuted)
                                                    }
                                                }
                                                Spacer()
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, Spacing.md)
                                            .padding(.vertical, 12)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.pressable)
                                    }
                                }
                                .background(Color.surface)
                                .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
                                .cardShadow()
                                .padding(.horizontal, Spacing.edge)
                                .padding(.top, Spacing.sm)
                            }
                        } else if !hasTyped, !popularDests.isEmpty {
                            // Sin texto → chips de destinos populares
                            Label("Destinos populares", systemImage: "star")
                                .font(BT.footnoteBold)
                                .foregroundStyle(Color.inkMuted)
                                .padding(.horizontal, Spacing.edge)
                                .padding(.top, Spacing.lg)
                                .padding(.bottom, Spacing.sm)

                            ChipFlow(items: popularDests, selectedId: selectedDest?.id) { dest in
                                Haptic.select()
                                withAnimation(.spring(response: 0.25)) {
                                    selectedDest  = dest
                                    selectedPlace = nil
                                    searchText    = dest.name
                                }
                                fetchContext(id: dest.id, source: "destination")
                                UIApplication.shared.sendAction(
                                    #selector(UIResponder.resignFirstResponder),
                                    to: nil, from: nil, for: nil)
                            }
                            .padding(.horizontal, Spacing.edge)
                        }

                        // ── Community context card ───────────────
                        // Habla de buddies: Villa Rica V1 no la muestra (Keyla, 23 Nov 2026).
                        if HomeRowsView.showsBuddyTools,
                           selectedPlace != nil || selectedDest != nil || prefilledDestinationId != nil {
                            PlaceCommunityCard(context: placeContext, isLoading: isLoadingContext)
                                .padding(.horizontal, Spacing.edge)
                                .padding(.top, Spacing.sm)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }

                        // "¿Cuándo llegas?" quitado (Keyla, 19 Nov 2026): el trip empieza hoy, donde está.

                        // ── Planning questions ───────────────────────
                        if showPlanningQuestions {
                            sectionLabel("¿Ya lo tienes resuelto?", icon: "checklist")
                                .padding(.top, Spacing.xl)

                            VStack(spacing: Spacing.sm) {
                                PlanningToggleCard(
                                    icon: "bus.fill",
                                    title: "Cómo llegar",
                                    subtitle: "Bus, vuelo, ruta",
                                    isOn: $knowsHowToGet
                                )
                                PlanningToggleCard(
                                    icon: "house.fill",
                                    title: "Dónde hospedarte",
                                    subtitle: "Hotel, hostal, casa",
                                    isOn: $hasLodging
                                )
                            }
                            .padding(.horizontal, Spacing.edge)
                        }

                        if isPublishMode { publishExtras }

                        if !isPublishMode {
                        // ── CTA al final del scroll ─────────────────
                        Button {
                            guard canCreate, !isCreating else { return }
                            Haptic.medium()
                            createTrip()
                        } label: {
                            HStack(spacing: 8) {
                                if isCreating {
                                    ProgressView().tint(Color.inkInverse).scaleEffect(0.8)
                                } else {
                                    Text(submitTitle)
                                        .font(BT.footnoteBold)
                                    Image(systemName: "arrow.right")
                                        .font(.system(size: 13, weight: .bold))
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 52)
                            .background(canCreate ? Color.brand : Color.inkMuted.opacity(0.2))
                            .foregroundStyle(canCreate ? Color.inkInverse : Color.inkMuted)
                            .clipShape(Capsule())
                        }
                        .disabled(!canCreate || isCreating)
                        .padding(.horizontal, Spacing.edge)
                        .padding(.top, Spacing.xl)
                        .padding(.bottom, Spacing.xl)
                        }
                    }
        }
        .scrollDismissesKeyboard(.interactively)
        // Al buscar un sitio, las sugerencias quedan a la vista encima del
        // botón fijo de publicar (Keyla, 28 Nov 2026).
        .onChange(of: spotQuery) { _, _ in scrollToSpotEnd(scrollProxy) }
        .onChange(of: spotFieldFocused) { _, f in if f { scrollToSpotEnd(scrollProxy) } }
        }
        .background(Color.canvas)
        .safeAreaInset(edge: .bottom) {
            // Al publicar, el botón siempre a la vista (Keyla, 28 Nov 2026).
            if isPublishMode {
                Button {
                    guard canCreate, !isCreating else { return }
                    Haptic.medium()
                    createTrip()
                } label: {
                    HStack(spacing: 8) {
                        Text(submitTitle).font(BT.footnoteBold)
                        Image(systemName: "arrow.right").font(.system(size: 13, weight: .bold))
                    }
                    .frame(maxWidth: .infinity).frame(minHeight: 52)
                    .background(canCreate ? Color.brand : Color.inkMuted.opacity(0.2))
                    .foregroundStyle(canCreate ? Color.inkInverse : Color.inkMuted)
                    .clipShape(Capsule())
                }
                .disabled(!canCreate || isCreating)
                .padding(.horizontal, Spacing.edge)
                .padding(.top, Spacing.sm).padding(.bottom, Spacing.sm)
                .background(Color.canvas)
            }
        }
        .overlay {
            if isCreating {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView().tint(Color.ink)
                        Text("Creando tu trip…")
                            .font(BT.footnoteBold)
                            .foregroundStyle(Color.ink)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                    .background(Color.surface)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
                    .cardShadow()
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: isCreating)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task {
            do {
                popularDests = try await APIClient.shared.fetchDestinations()
            } catch {
                dlog("❌ [RegisterTrip] fetchDestinations error: \(error)")
                popularDestsLoadFailed = true
            }
            await prefillCurrentLocation()
        }
        // Vista previa = el MISMO visor de Comunidad (Keyla, 28 Nov 2026):
        // deslizar, zoom y cerrar se comportan igual que al publicarlo.
        .fullScreenCover(item: $previewJourney) { j in
            // Igual que Comunidad: zoom nativo de iOS desde la tarjeta (Keyla, 28 Nov 2026).
            {
                var v = StoryViewerSheet(journeys: [j], start: j, systemDismiss: PhotoZoom.systemAvailable)
                v.hidesStatusBar = false
                v.showsReactions = false
                return v
            }()
                .photoZoomDestination(id: "preview-\(previewIndex)", in: previewZoom)
        }
        .task(id: isPublishMode) { if isPublishMode, me == nil { me = try? await APIClient.shared.fetchCurrentUser() } }
        .alert("No pudimos crear tu trip", isPresented: $showCreateError) {
            Button("Reintentar") { createTrip() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Revisa tu conexión e inténtalo de nuevo.")
        }
    }

    // MARK: – Place context (community card)

    private func fetchContext(id: String, source: String) {
        contextTask?.cancel()
        placeContext     = nil
        isLoadingContext = true
        // Nominatim-only: sin DB → pioneer inmediato, sin llamada al backend
        if source == "nominatim" {
            placeContext     = APIPlaceContext(buddies: 0, totalBuddies: 0, stories: 0, status: "pioneer")
            isLoadingContext = false
            return
        }
        contextTask = Task {
            do {
                let ctx = try await APIClient.shared.fetchPlaceContext(id: id, source: source)
                await MainActor.run { placeContext = ctx; isLoadingContext = false }
            } catch {
                dlog("❌ [context] id=\(id) error: \(error)")
                await MainActor.run { isLoadingContext = false }
            }
        }
    }

    // MARK: – Prefill con la ubicación actual

    @State private var prefilledDestinationName: String = ""

    /// Resuelve el GPS contra el backend y deja el campo listo con el lugar
    /// donde el usuario está. Si no hay permiso, fix o destino resuelto, el
    /// formulario se queda vacío como antes.
    private func prefillCurrentLocation() async {
        guard searchText.isEmpty, selectedDest == nil, selectedPlace == nil else { return }
        guard let loc = LocationService.current?.stableLocation
                     ?? LocationService.current?.userLocation else { return }
        do {
            guard let resolved = try await APIClient.shared.resolveLocation(
                lat: loc.coordinate.latitude,
                lng: loc.coordinate.longitude) else { return }
            await MainActor.run {
                guard searchText.isEmpty, selectedDest == nil, selectedPlace == nil else { return }
                prefilledDestinationId   = resolved.destinationId
                prefilledDestinationName = resolved.destinationName
                searchText               = resolved.destinationName
                fetchContext(id: resolved.destinationId, source: "destination")
            }
        } catch {
            dlog("❌ [RegisterTrip] prefill resolveLocation: \(error)")
        }
    }

    // MARK: – Search (debounced live search via /search/places)

    private func triggerSearch(query: String) {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else {
            searchResults    = []
            lastValidResults = []
            isSearching      = false
            return
        }
        isSearching = true
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            do {
                let results = try await APIClient.shared.searchPlaces(query: q)
                await MainActor.run {
                    if results.isEmpty {
                        // Si el servidor devuelve vacío, mantener el último batch útil
                        searchResults = lastValidResults
                    } else {
                        searchResults    = results
                        lastValidResults = results
                    }
                    isSearching = false
                }
            } catch {
                dlog("❌ [triggerSearch] q=\(q) error: \(error)")
                await MainActor.run { isSearching = false }
            }
        }
    }

    // MARK: – Create trip via buddy-core

    /// Destino elegido para listar sus sitios.
    private var currentDestinationId: String? { selectedDest?.id ?? prefilledDestinationId }

    @ViewBuilder
    private var publishExtras: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            // Descripción (opcional), hasta 300 caracteres.
            VStack(alignment: .leading, spacing: 8) {
                optionalLabel("Descripción", icon: "pencil")
                TextField("Cuenta en pocas palabras cómo fue tu trip…", text: $descriptionText, axis: .vertical)
                    .lineLimit(4...6)
                    .font(BT.callout).foregroundStyle(Color.ink)
                    .focused($descriptionFocused)
                    .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 30)
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        Text("\(descriptionText.count)/280").font(BT.caption1).foregroundStyle(Color.inkMuted)
                            .padding(12)
                    }
                    .onChange(of: descriptionText) { _, t in
                        if t.count > 280 { descriptionText = String(t.prefix(280)) }
                    }
            }
            // Sitios destacados (Keyla, 28 Nov 2026): un buscador. Sugiere los
            // sitios de Buddy del destino (más cercanos primero) y, si no está,
            // "Agregar «…»" lo guarda como etiqueta solo de este trip.
            VStack(alignment: .leading, spacing: 10) {
                optionalLabel("Sitios destacados", icon: "storefront")
                if !selectedSpotIds.isEmpty || !customSpotLabels.isEmpty {
                    FlowLayout(spacing: 8) {
                        ForEach(selectedSpotIds, id: \.self) { id in
                            if let sp = spots.first(where: { $0.id == id }) {
                                selectedChip(sp.name) { selectedSpotIds.removeAll { $0 == id } }
                            }
                        }
                        ForEach(customSpotLabels, id: \.self) { label in
                            selectedChip(label) { customSpotLabels.removeAll { $0 == label } }
                        }
                    }
                }
                if spotCount < 10 {
                    HStack(spacing: Spacing.sm) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Color.inkMuted).font(.system(size: 15))
                        TextField("Busca o agrega un sitio", text: $spotQuery)
                            .font(BT.callout)
                            // Nombres de lugares: sin autocorrector ("Cascada" no es "Cascade").
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.words)
                            .focused($spotFieldFocused)
                            .submitLabel(.done)
                            .onSubmit { addTypedSpot() }
                            .onChange(of: spotQuery) { _, t in if t.count > 60 { spotQuery = String(t.prefix(60)) } }
                        if !spotQuery.isEmpty {
                            Button { spotQuery = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Color.inkMuted)
                            }
                            .accessibilityLabel("Borrar búsqueda")
                        }
                    }
                    .padding(.horizontal, 16).frame(height: 52)
                    .background(Color.surface, in: Capsule())
                    .cardShadow()
                    if spotFieldFocused || !spotQuery.isEmpty { spotSuggestions }
                    Color.clear.frame(height: 1).id("spotEnd")
                } else {
                    Text("Llegaste al máximo de 10 sitios.").font(BT.caption1).foregroundStyle(Color.inkMuted)
                }
            }
        }
        .padding(.horizontal, Spacing.edge)
        .padding(.top, Spacing.lg)
        .task(id: currentDestinationId) { await loadSpots() }
    }

    private func scrollToSpotEnd(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("spotEnd", anchor: .bottom) }
        }
    }

    private var spotCount: Int { selectedSpotIds.count + customSpotLabels.count }

    /// Sin tildes ni mayúsculas, para buscar "cafe" y encontrar "Café".
    private func norm(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespaces)
    }

    private var spotMatches: [APIPlace] {
        let q = norm(spotQuery)
        let free = spots.filter { !selectedSpotIds.contains($0.id) }
        return Array((q.isEmpty ? free : free.filter { norm($0.name).contains(q) }).prefix(5))
    }

    /// "Agregar «…»" solo si lo escrito no es ya un sitio de Buddy ni uno agregado.
    private var canAddTyped: Bool {
        let q = norm(spotQuery)
        guard !q.isEmpty else { return false }
        return !spots.contains { norm($0.name) == q } && !customSpotLabels.contains { norm($0) == q }
    }

    @ViewBuilder private var spotSuggestions: some View {
        let rows = spotMatches
        if !rows.isEmpty || canAddTyped {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, sp in
                    if i > 0 { Divider().padding(.leading, 44) }
                    Button { Haptic.select(); pick(sp) } label: {
                        HStack(spacing: 12) {
                            LocationPin(size: 15).frame(width: 20)
                            Text(sp.name).font(BT.callout).foregroundStyle(Color.ink).lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 16).frame(height: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if canAddTyped {
                    if !rows.isEmpty { Divider().padding(.leading, 44) }
                    Button { Haptic.select(); addTypedSpot() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "plus").font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.brand).frame(width: 20)
                            Text("Agregar «\(spotQuery.trimmingCharacters(in: .whitespaces))»")
                                .font(BT.footnoteBold).foregroundStyle(Color.brand).lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 16).frame(height: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .cardShadow()
        }
    }

    private func pick(_ sp: APIPlace) {
        guard spotCount < 10, !selectedSpotIds.contains(sp.id) else { return }
        selectedSpotIds.append(sp.id)
        spotQuery = ""
        spotFieldFocused = true   // seguir agregando sin volver a tocar el campo
    }

    /// Lo escrito: si es un sitio de Buddy, se elige ese; si no, queda como etiqueta.
    private func addTypedSpot() {
        let text = spotQuery.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, spotCount < 10 else { return }
        if let sp = spots.first(where: { norm($0.name) == norm(text) }) { pick(sp); return }
        if !customSpotLabels.contains(where: { norm($0) == norm(text) }) { customSpotLabels.append(text) }
        spotQuery = ""
        spotFieldFocused = true
    }

    private func selectedChip(_ title: String, remove: @escaping () -> Void) -> some View {
        Button { Haptic.select(); remove() } label: {
            HStack(spacing: 6) {
                Text(title).font(BT.footnoteBold).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(Color.inkInverse)
            .padding(.horizontal, 14).frame(height: 36)
            .background(Color.brand, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Quitar \(title)")
    }

    private func optionalLabel(_ title: String, icon: String, optional: Bool = true) -> some View {
        HStack(spacing: 12) {
            AppIcon(name: icon, size: 17)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.brand)
                .frame(width: 40, height: 40)
                .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 12))
            Text(title).font(.system(.title3).weight(.bold)).foregroundStyle(Color.ink)
                .accessibilityAddTraits(.isHeader)
            if optional { Text("(opcional)").font(BT.footnote).foregroundStyle(Color.inkMuted) }
        }
    }

    // MARK: – Publicar: cabecera y pre-visualización

    @ViewBuilder
    private var publishHeader: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            // Título grande como "Tus trips"; sin ícono (Keyla, 28 Nov 2026).
            VStack(alignment: .leading, spacing: 4) {
                Text("Publica tu trip")
                    .font(.system(.largeTitle).weight(.bold))
                    .foregroundStyle(Color.brand)
                    .accessibilityAddTraits(.isHeader)
                Text("Comparte tu viaje con la comunidad.")
                    .font(BT.subhead).foregroundStyle(Color.inkMuted)
            }
            if !previewPhotos.isEmpty {
                VStack(spacing: 10) {
                    previewCollage
                    Text("Así se verá en Comunidad")
                        .font(BT.caption1).foregroundStyle(Color.inkMuted)
                }
                .padding(.top, Spacing.sm)
            }
        }
        .padding(.horizontal, Spacing.edge)
        .padding(.top, Spacing.sm)
        .padding(.bottom, Spacing.lg)
    }

    /// Las portadas como las tarjetas de "Trips publicados" (Keyla, 28 Nov 2026).
    private var previewCollage: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(previewPhotos.indices, id: \.self) { i in
                    // Igual que las tarjetas de Comunidad (StoryCarouselCard): botón
                    // .pressable que abre el visor directo, zoom en el botón y la
                    // sombra FUERA de la fuente del zoom; con la sombra dentro, la
                    // foto volvía a un marco más grande y "vibraba" al llegar.
                    Button {
                        Haptic.light()
                        previewIndex = i
                        previewJourney = makePreviewJourney()
                    } label: {
                        Image(uiImage: previewPhotos[i]).resizable().scaledToFill()
                            .frame(width: 168, height: 210)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.pressable)
                    .photoZoomSource(id: "preview-\(i)", in: previewZoom)
                    .cardShadow()
                    .accessibilityLabel("Ver portada \(i + 1)")
                }
            }
            .padding(.horizontal, Spacing.edge)
            // Centrado cuando cabe; si hay más portadas, se desliza.
            .frame(minWidth: UIScreen.main.bounds.width)
        }
        .padding(.horizontal, -Spacing.edge)
    }

    /// Arma la publicación tal como la mandará el servidor, con las fotos locales
    /// en la caché de imágenes, para abrirla en el visor real.
    private func makePreviewJourney() -> APIJourney? {
        let token = previewToken
        let urls: [String] = previewPhotos.enumerated().compactMap { i, img in
            guard let u = URL(string: "https://preview.buddy.local/\(token)/\(i).jpg") else { return nil }
            ImageCache.shared.set(img, for: u)
            return u.absoluteString
        }
        let t = searchText.trimmingCharacters(in: .whitespaces)
        let dest = selectedDest?.name ?? selectedPlace?.title ?? (t.isEmpty ? "Mi viaje" : t)
        let names = selectedSpotIds.compactMap { id in spots.first { $0.id == id }?.name } + customSpotLabels
        let desc = descriptionText.trimmingCharacters(in: .whitespacesAndNewlines)
        var json: [String: Any] = [
            "id": "preview-\(token)", "status": "completed",
            "destination": ["id": NSNull(), "name": dest, "city": dest],
            "users": ["full_name": me?.fullName ?? "Tú", "avatar_url": me?.avatarUrl ?? NSNull()],
            "page_thumbs": urls,
            "spot_names": names,
        ]
        if !desc.isEmpty { json["description"] = desc }
        do {
            let data = try JSONSerialization.data(withJSONObject: json)
            return try JSONDecoder.buddy.decode(APIJourney.self, from: data)
        } catch {
            dlog("[RegisterTrip] vista previa no se pudo armar: \(error)")
            return nil
        }
    }

    /// Lugar que verá la comunidad: "Villa Rica · Plaza de Villa Rica, Aneczú".
    private var previewPlaceName: String {
        let t = searchText.trimmingCharacters(in: .whitespaces)
        let dest = selectedDest?.name ?? selectedPlace?.title ?? (t.isEmpty ? "Mi viaje" : t)
        let names = selectedSpotIds.compactMap { id in spots.first { $0.id == id }?.name } + customSpotLabels
        return TripPlaceLine.make(destination: dest, spots: names)
    }

    private func loadSpots() async {
        guard let dest = currentDestinationId, dest != spotsForDestination else { return }
        let list = (try? await APIClient.shared.fetchPlaces(destinationId: dest)) ?? []
        await MainActor.run {
            spotsForDestination = dest
            // Más cercanos primero (sin ubicación: orden del servidor).
            let here = locationService.userLocation
            spots = list.filter { $0.active != false }.sorted { a, b in
                guard let here else { return false }
                return here.distance(from: CLLocation(latitude: a.lat, longitude: a.lng))
                     < here.distance(from: CLLocation(latitude: b.lat, longitude: b.lng))
            }
            selectedSpotIds.removeAll { id in !spots.contains { $0.id == id } }
        }
    }

    private func createTrip() {
        // Resolver qué enviar al backend según el origen del lugar seleccionado
        var destinationId: String? = selectedDest?.id ?? prefilledDestinationId
        var placeId:       String? = nil
        var osmId:         String? = nil
        var lat:           Double? = nil
        var lng:           Double? = nil

        if let place = selectedPlace {
            switch place.source {
            case "place":       placeId       = place.id
            case "destination": destinationId = destinationId ?? place.id
            default:
                // nominatim: mandar el osmKey para que backend lo resuelva sin reverse geocoding
                lat = place.lat; lng = place.lng
                if place.id.hasPrefix("N") || place.id.hasPrefix("W") || place.id.hasPrefix("R") {
                    osmId = place.id
                }
            }
        }

        guard destinationId != nil || placeId != nil || (lat != nil && lng != nil) else { return }

        isCreating = true
        Task {
            // defer garantiza que isCreating baje aunque el Task sea cancelado o
            // la vista desaparezca antes de que el do/catch complete.
            defer { Task { await MainActor.run { isCreating = false } } }
            do {
                let journey = try await APIClient.shared.createJourney(
                    destinationId: destinationId,
                    placeId:       placeId,
                    spotIds:       isPublishMode ? selectedSpotIds : [],
                    spotLabels:    isPublishMode ? customSpotLabels : [],
                    osmId:         osmId,
                    lat:           lat,
                    lng:           lng,
                    description:   isPublishMode ? descriptionText.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
                    arrivalAt:     quickOption == .here ? nil : selectedDate,
                    knowsHowToGet: quickOption == .here ? nil : knowsHowToGet,
                    hasLodging:    quickOption == .here ? nil : hasLodging
                )
                await MainActor.run {
                    createdJourney = journey
                    onJourneyCreated(journey)
                }
            } catch {
                dlog("❌ [createTrip] error: \(error)")
                await MainActor.run { showCreateError = true }
            }
        }
    }

    // MARK: – Helpers

    @ViewBuilder
    private func sectionLabel(_ text: String, icon: String) -> some View {
        // Igual que "Historias de viajeros": icono en cuadro pale sage + título.
        HStack(spacing: 12) {
            AppIcon(name: icon, size: 17)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.brand)
                .frame(width: 40, height: 40)
                .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 12))
            Text(text)
                .font(.system(.title3).weight(.bold))
                .foregroundStyle(Color.ink)
                .accessibilityAddTraits(.isHeader)
        }
            .padding(.horizontal, Spacing.edge)
            .padding(.bottom, Spacing.sm)
    }

    private var tomorrow: Date {
        Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
    }

    private static let longDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_PE")
        f.dateFormat = "EEEE, d 'de' MMMM"
        return f
    }()

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_PE")
        f.dateFormat = "d MMM"
        return f
    }()

    private func formattedDate(_ date: Date) -> String {
        let s = Self.longDateFormatter.string(from: date)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    private func shortDate(_ date: Date) -> String {
        Self.shortDateFormatter.string(from: date)
    }
}

// MARK: – PLACE COMMUNITY CARD

struct PlaceCommunityCard: View {
    let context: APIPlaceContext?
    let isLoading: Bool

    var body: some View {
        Group {
            if isLoading || context == nil {
                // Skeleton mientras carga
                VStack(alignment: .leading, spacing: 10) {
                    SkeletonBox(cornerRadius: 6).frame(width: 140, height: 14)
                    SkeletonBox(cornerRadius: 6).frame(maxWidth: .infinity, minHeight: 14)
                    SkeletonBox(cornerRadius: 6).frame(width: 100, height: 11)
                }
                .padding(Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.surface)
                .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
                .cardShadow()
            } else if let ctx = context {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    // Estado de comunidad
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor(ctx.status))
                            .frame(width: 8, height: 8)
                        Text(statusHeadline(ctx.status))
                            .font(BT.footnoteBold)
                            .foregroundStyle(Color.ink)
                    }

                    Text(statusCopy(ctx.status))
                        .font(BT.callout)
                        .foregroundStyle(Color.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)

                    // Conteos solo si hay algo que mostrar
                    if ctx.buddies > 0 || ctx.stories > 0 {
                        HStack(spacing: Spacing.md) {
                            if ctx.buddies > 0 {
                                Label("\(ctx.buddies) budd\(ctx.buddies == 1 ? "y" : "ies")", systemImage: "person.2")
                                    .font(BT.caption1)
                                    .foregroundStyle(Color.inkMuted)
                            }
                            if ctx.stories > 0 {
                                Label("\(ctx.stories) histori\(ctx.stories == 1 ? "a" : "as")", systemImage: "book")
                                    .font(BT.caption1)
                                    .foregroundStyle(Color.inkMuted)
                            }
                        }
                    }
                }
                .padding(Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(statusBackgroundColor(ctx.status))
                .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
                .overlay(RoundedRectangle(cornerRadius: Radius.lg).strokeBorder(statusBorderColor(ctx.status), lineWidth: 1))
                .cardShadow()
            }
        }
    }

    private func statusColor(_ status: String) -> Color {
        switch status {
        case "active":  return Color.brand
        case "growing": return Color.terracotta
        default:        return Color.inkMuted
        }
    }

    private func statusBackgroundColor(_ status: String) -> Color {
        switch status {
        case "active":  return Color.paleSage
        case "growing": return Color.surface
        default:        return Color.surface
        }
    }

    private func statusBorderColor(_ status: String) -> Color {
        switch status {
        case "active":  return Color.clear
        case "growing": return Color.clear
        default:        return Color.clear
        }
    }

    private func statusHeadline(_ status: String) -> String {
        switch status {
        case "active":  return "Comunidad activa"
        case "growing": return "Comunidad creciendo"
        default:        return "Sé el primero aquí"
        }
    }

    private func statusCopy(_ status: String) -> String {
        switch status {
        case "active":  return "Siempre encontrarás a alguien que te ayude."
        case "growing": return "Ya hay personas ayudando en esta zona."
        default:        return "Todavía no hay buddies en este lugar. Puedes crear el primer trip."
        }
    }
}

// MARK: – CHIP FLOW (wrapping layout)

struct ChipFlow: View {
    let items: [APIDestination]
    let selectedId: String?
    let onSelect: (APIDestination) -> Void

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(items) { dest in
                DestinationChip(
                    name: dest.name,
                    isSelected: selectedId == dest.id,
                    onTap: { onSelect(dest) }
                )
            }
        }
    }
}

// MARK: – FLOW LAYOUT (self-sizing wrapping container)

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = max(proposal.width ?? 0, 1)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxY: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
            maxY = y + rowHeight
        }
        return CGSize(width: width, height: max(maxY, 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard bounds.width > 0 else { return }
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}

// MARK: – DESTINATION CHIP

struct DestinationChip: View {
    let name: String
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 5) {
                LocationPin(size: 14)
                    .font(.system(size: 12, weight: .semibold))
                Text(name)
                    .font(BT.footnoteBold)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 44)
            .background(isSelected ? Color.brand : Color.surface)
            .foregroundStyle(isSelected ? Color.inkInverse : Color.brand)
            .clipShape(Capsule())
            .cardShadow()
        }
        .buttonStyle(.pressable)
    }
}

// MARK: – PLANNING TOGGLE CARD

struct PlanningToggleCard: View {
    let icon: String
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: Spacing.md) {
            Image(systemName: icon.replacingOccurrences(of: ".fill", with: ""))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.brand)
                .frame(width: 40, height: 40)
                .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 12))

            Toggle(isOn: $isOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(BT.footnoteBold)
                        .foregroundStyle(Color.ink)
                    Text(subtitle)
                        .font(BT.caption1)
                        .foregroundStyle(Color.inkMuted)
                }
            }
            .tint(Color.brand)
            .onChange(of: isOn) { _, _ in Haptic.select() }
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, 14)
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
        .cardShadow()
    }
}

// MARK: – QUICK OPTION CARD

struct QuickOptionCard: View {
    let icon: String
    let title: String
    let subtitle: String
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: { Haptic.select(); onTap() }) {
            VStack(alignment: .leading, spacing: 6) {
                AppIcon(name: icon, size: 16)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.inkInverse : Color.brand)
                    .frame(width: 36, height: 36)
                    .background(isSelected ? Color.brand : Color.paleSage, in: RoundedRectangle(cornerRadius: 10))
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.ink)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2, reservesSpace: true)
                Text(subtitle.isEmpty ? " " : subtitle)
                    .font(BT.caption1)
                    .foregroundStyle(Color.inkMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.md)
            .background(isSelected ? Color.paleSage : Color.surface)
            .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
            .overlay(RoundedRectangle(cornerRadius: Radius.lg).strokeBorder(
                isSelected ? Color.brand : .clear, lineWidth: 1.5))
            .cardShadow()
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(subtitle.isEmpty ? title : "\(title), \(subtitle)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}


/// Línea del lugar en el visor (Keyla, 28 Nov 2026): "Villa Rica · Plaza, Aneczú".
enum TripPlaceLine {
    static func make(destination: String, spots: [String]) -> String {
        let s = spots.filter { !$0.isEmpty && $0 != destination }
        return s.isEmpty ? destination : "\(destination) · \(s.joined(separator: ", "))"
    }
}
