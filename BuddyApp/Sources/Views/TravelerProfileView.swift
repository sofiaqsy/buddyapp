import SwiftUI

// MARK: – Perfil público de otro viajero
//
// Solo lectura: quién es, qué lugares recomienda y qué trips publicó. El id
// llega de `journey.users?.id` (traveler.id — ver migración 014, que lo añadió
// justo para poder abrir este perfil). Si un autor viene sin id, el nombre no
// se puede tocar: no hay perfil que abrir.

struct TravelerProfileView: View {
    let travelerId: String
    /// Nombre y avatar que ya tenía la tarjeta: evitan una cabecera vacía
    /// mientras carga el perfil.
    var previewName: String? = nil
    var previewAvatarUrl: String? = nil

    @State private var user: APIUser? = nil
    @State private var shares: [APIPlaceCard] = []
    @State private var trips: [APIJourney] = []
    @State private var isLoading = true
    @State private var tripsHasMore = false
    @State private var tripsCursor: String? = nil
    @State private var isLoadingMore = false
    @State private var selectedStory: APIJourney? = nil
    @State private var loadedOnce = false
    @State private var showAllShares = false
    @Namespace private var photoZoom
    @State private var zoomId: String? = nil
    @State private var openPlace: APIPlaceCard? = nil
    @State private var failed = false
    @State private var viewingStatus: StatusGroup? = nil
    @State private var profileTab = "fotos"
    @State private var openRecommendation: APIPlaceCard? = nil

    private var displayName: String {
        (user?.fullName ?? previewName ?? "Viajero").capitalized
    }

    // Se abre con push dentro de la navegación de la pestaña (pantalla
    // completa, botón atrás del sistema), no como hoja (Keyla, 19 Nov 2026).
    var body: some View {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: Spacing.lg) {
                    header
                    if isLoading {
                        skeleton
                    } else if failed && user == nil {
                        retry
                    } else {
                        // Como Yo · Tu perfil: pestañas Fotos | Recomendaciones, sin Guardados
                        // (Keyla, 13 Dic 2026).
                        if shares.isEmpty && trips.isEmpty { emptyState } else { tabsSection }
                    }
                    Spacer().frame(height: 40)
                }
                .padding(.top, Spacing.lg)
            }
            .tracksScreen(.travelerProfile)
            .background(Color.canvas)
            // Jalar hacia abajo actualiza sin pantalla de carga.
            .refreshable { await load(silent: true) }
            .navigationBarTitleDisplayMode(.inline)
            // Sin el «Back» del sistema en inglés: solo la flecha (y el gesto de volver sigue).
            .toolbarRole(.editor)
            // Pantalla interior: sin la barra de pestañas, desde cualquier entrada (3 Dic 2026).
            .hidesBuddyTabBar()
            // Estándar de publicaciones (Keyla, 1 Dic 2026): todo trip abre Publicación.
            .navigationDestination(item: Binding(
                get: { selectedStory.map { TripPostRoute(journey: $0) } },
                set: { if $0 == nil { selectedStory = nil } })) { r in
                TripCommentsView(journey: r.journey, post: true)
            }
            .navigationDestination(item: $openPlace) { PlaceDestination(card: $0) }
            .navigationDestination(item: $openRecommendation) { c in
                MyRecommendationView(card: c, travelerId: travelerId, authorName: displayName,
                                     authorAvatar: user?.avatarUrl ?? previewAvatarUrl, isMine: false)
            }
            .fullScreenCover(item: $viewingStatus) { g in StatusViewerView(groups: [g], startGroup: 0) }
            .navigationDestination(isPresented: $showAllShares) {
                MySharesView(travelerId: travelerId, onOpen: { openPlace = $0 }, isMine: false)
            }
            // Una sola vez: volver de un lugar o una foto no recarga el perfil ni
            // mueve lo que se estaba viendo (Keyla, 21 Nov 2026).
            .task {
                guard !loadedOnce else { return }
                loadedOnce = true
                await load()
            }
    }

    // MARK: – Cabecera

    /// Mismo encabezado que Yo · Tu perfil (Keyla, 3 Dic 2026): foto (se abre en
    /// grande), nombre, desde cuándo viaja y, donde Yo tiene Editar, Seguir.
    private var header: some View {
        // Centrado como Yo · Tu perfil (Keyla, 13 Dic 2026): aro si tiene estado,
        // y la línea de recomendaciones debajo del nombre.
        ProfileIdentityHeader(avatarUrl: user?.avatarUrl ?? previewAvatarUrl,
                              name: displayName,
                              subtitle: subtitleLine,
                              statusRing: statusGroup != nil,
                              centered: true,
                              statsLine: statsLine,
                              onRingTap: { viewingStatus = statusGroup }) {
            HStack(spacing: 6) {
                if let bio = user?.bio, !bio.isEmpty { ProfileStatusPill(text: bio) }
                // No en el propio perfil ni para invitados.
                if Session.isVerified, travelerId.lowercased() != Session.travelerId?.lowercased() {
                    FollowButton(travelerId: travelerId, compact: true)
                }
            }
        }
        .padding(.horizontal, Spacing.edge)
    }

    private var statusGroup: StatusGroup? {
        StatusStore.shared.others.first { $0.traveler.id.lowercased() == travelerId.lowercased() }
    }

    /// «12 recomendaciones», como la línea de Yo (sin conteos en cero).
    private var statsLine: AttributedString? {
        guard !shares.isEmpty else { return nil }
        var num = AttributedString("\(shares.count)"); num.font = .system(size: 14, weight: .bold)
        return num + AttributedString(shares.count == 1 ? " recomendación" : " recomendaciones")
    }

    /// "Buddy en Villa Rica · 12 apoyos" o, si no es buddy, desde cuándo viaja.
    private var subtitleLine: String? {
        if let bp = user?.buddyProfile {
            var parts: [String] = []
            if let dest = bp.destination?.name { parts.append("Buddy en \(dest)") } else { parts.append("Buddy") }
            return parts.joined(separator: " · ")
        }
        if let since = user?.memberSince {
            return "Viajando desde \(BuddyFormat.monthYear.string(from: since))"
        }
        return nil
    }

    // MARK: – Secciones

    private var tabsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SegmentedTabs(options: [.init(id: "fotos", label: "Fotos"),
                                    .init(id: "recomendaciones", label: "Recomendaciones", weight: 1.45)],
                          selection: $profileTab)
                .padding(.horizontal, Spacing.edge)
            if profileTab == "fotos" {
                if trips.isEmpty {
                    Text("Todavía no ha publicado fotos.").font(BT.callout).foregroundStyle(Color.inkMuted)
                        .frame(maxWidth: .infinity).padding(.vertical, Spacing.xl)
                } else {
                    ProfileTripsGrid(journeys: trips, hasMore: tripsHasMore,
                                     onTap: { zoomId = $0.id; selectedStory = $0 },
                                     onReachEnd: { Task { await loadMoreTrips() } },
                                     zoomNamespace: photoZoom,
                                     visibleId: selectedStory == nil ? nil : zoomId)
                }
            } else {
                VStack(spacing: 10) {
                    if shares.isEmpty {
                        Text("Todavía no recomienda lugares.").font(BT.callout).foregroundStyle(Color.inkMuted)
                            .frame(maxWidth: .infinity).padding(.vertical, Spacing.xl)
                    }
                    ForEach(shares, id: \.id) { place in
                        // La misma pantalla que tus recomendaciones en Yo (Keyla, 13 Dic 2026).
                        Button { openRecommendation = place } label: { RecommendationRow(card: place) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Spacing.edge)
            }
        }
        .padding(.top, 8)
    }

    /// Como «Lugares que recomiendas» en Yo, sin la tarjeta Recomendar.
    private var sharesSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            ProfileSectionHeader(eyebrow: "RECOMENDACIONES", title: "Lugares que recomienda") {
                if shares.count > 1 {
                    Button { showAllShares = true } label: { ProfileSeeAllPill(count: shares.count) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Ver los \(shares.count) lugares que recomienda")
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(shares) { place in
                        Button { openPlace = place } label: { RecommendedPlaceTile(card: place, width: 168) }
                            .buttonStyle(.plain)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Spacing.edge)
            }
        }
    }

    /// La misma grilla de fotos que Yo.
    private var tripsSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            ProfileSectionHeader(title: "Fotos") { EmptyView() }
            ProfileTripsGrid(journeys: trips, hasMore: tripsHasMore,
                             onTap: { zoomId = $0.id; selectedStory = $0 },
                             onReachEnd: { Task { await loadMoreTrips() } },
                             zoomNamespace: photoZoom,
                             visibleId: selectedStory == nil ? nil : zoomId)
        }
    }

    private var emptyState: some View {
        Text("Todavía no ha publicado nada.")
            .font(BT.callout)
            .foregroundStyle(Color.inkMuted)
            .frame(maxWidth: .infinity)
            .padding(.vertical, Spacing.xl)
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SkeletonBox(cornerRadius: 12).frame(height: 158)
                .padding(.horizontal, Spacing.edge)
            SkeletonBox(cornerRadius: 16).frame(height: 240)
                .padding(.horizontal, Spacing.edge)
        }
        .skeletonPulse()
    }

    private var retry: some View {
        VStack(spacing: Spacing.sm) {
            Text("No pudimos cargar este perfil")
                .font(BT.callout)
                .foregroundStyle(Color.inkMuted)
            Button {
                Task { await load() }
            } label: {
                Text("Reintentar")
                    .font(BT.footnoteBold)
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, Spacing.lg)
                    .padding(.vertical, 10)
                    .background(Color.surface)
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(Color.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.xl)
    }

    // MARK: – Carga
    //
    // Las tres llamadas son independientes: van juntas para que el perfil abra
    // en el tiempo de la más lenta, no en la suma.

    private func load(silent: Bool = false) async {
        if !silent { isLoading = true }
        failed = false
        async let userTask   = try? APIClient.shared.fetchUser(id: travelerId)
        async let sharesTask = try? APIClient.shared.fetchUserShares(travelerId: travelerId)
        async let tripsTask  = try? APIClient.shared.fetchUserTrips(travelerId: travelerId)
        let (u, s, t) = await (userTask, sharesTask, tripsTask)
        dlog("👤 [TravelerProfile] id=\(travelerId.prefix(8)) user=\(u != nil) shares=\(s?.count ?? -1) trips=\(t?.items.count ?? -1)")
        user   = u
        shares = s ?? []
        trips  = t?.items ?? []
        tripsHasMore = t?.hasMore ?? false
        tripsCursor = t?.nextCursor
        if !(silent && u == nil) { failed = (u == nil) }
        isLoading = false
    }

    /// Siguiente página con el cursor del servidor (cuántos trips ya llegaron).
    private func loadMoreTrips() async {
        guard tripsHasMore, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        guard let page = try? await APIClient.shared.fetchUserTrips(travelerId: travelerId, cursor: tripsCursor) else {
            tripsHasMore = false; return
        }
        let nuevos = page.items.filter { n in !trips.contains { $0.id == n.id } }
        trips += nuevos
        tripsCursor = page.nextCursor
        tripsHasMore = page.hasMore && page.nextCursor != nil && !nuevos.isEmpty
    }
}
