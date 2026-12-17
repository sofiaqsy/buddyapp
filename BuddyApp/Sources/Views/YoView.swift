import SwiftUI
import PhotosUI
import AuthenticationServices
import CoreLocation
import MapKit

// MARK: – YO (PROFILE)


struct YoView: View {
    @EnvironmentObject var authState: AuthState
    @EnvironmentObject var routeStore: RouteStore
    @ObservedObject private var otherUnread = OtherAccountsUnread.shared
    @EnvironmentObject var router: AppRouter
    @EnvironmentObject var locationService: LocationService
    @State private var user: APIUser? = nil
    @ObservedObject private var statuses = StatusStore.shared
    @State private var stickers: [APIUserSticker] = []
    @State private var journeys: [APIJourney] = []

    /// Lugar cuya Publicación se está cargando (muestra un indicador en su tarjeta).
    @State private var openingShareId: String? = nil

    /// Abre la Publicación del lugar recomendado; si no hay trip, la ficha del lugar.
    /// El trip de una recomendación no siempre está en «Mis fotos» (nace sin
    /// trip_id), así que se busca también en la galería del lugar.
    /// Abre «Tu recomendación» del lugar (Keyla, 4 Dic 2026); desde ahí cada visita abre su Publicación.
    private func openShare(_ place: APIPlaceCard) {
        navPath.append(MyRecommendationRoute(card: place))
    }

    private func openSharePublication(_ place: APIPlaceCard) {
        func match(_ list: [APIJourney]) -> APIJourney? {
            list.filter { ($0.spotId == place.id || $0.spot?.id == place.id) && $0.status != "cancelled" }
                .max { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
        }
        func open(_ j: APIJourney?) {
            if let j {
                navPath.append(TripPostRoute(journey: j, authorName: user?.fullName, authorAvatar: user?.avatarUrl, spotCard: place))
            } else {
                navPath.append(RecommendPlaceRoute(card: place))
            }
        }
        if let j = match(journeys) { open(j); return }
        // La galería del lugar trae cada trip con su viajero: se toma el mío más
        // reciente y se pide completo antes de abrir.
        guard openingShareId == nil else { return }
        openingShareId = place.id
        Task {
            defer { openingShareId = nil }
            let g = try? await APIClient.shared.fetchSpotGallery(spotId: place.id)
            let mine = g?.visits.filter { $0.travelerId == user?.id }
                .max { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
            if let mine, let j = try? await APIClient.shared.fetchJourney(id: mine.journeyId) {
                navPath.append(TripPostRoute(journey: j, photoUrl: mine.photos.first,
                                             authorName: user?.fullName, authorAvatar: user?.avatarUrl, spotCard: place))
            } else {
                open(nil)
            }
        }
    }
    /// Lugares que recomienda — sección aparte de los viajes propios.
    @State private var shares: [APIPlaceCard] = []
    @State private var inviteBusiness: ProtoBusiness? = nil
    /// Trip en curso abierto en su editor (Keyla, 28 Nov 2026).
    @State private var tripEditorJourney: APIJourney?
    @State private var cancelTripTarget: APIJourney?
    @State private var pendingRecommendPlace: APIPlaceCard?
    @State private var showCompartirLugar = false
    @State private var showRecomendarForm = false
    /// Journey creado por la sheet, en espera del onDismiss para recargar. El
    /// perfil no puede refrescar antes: la sheet sigue arriba y el usuario
    /// vería la lista moverse debajo.
    @State private var pendingShareJourney: APIJourney? = nil
    /// Recomendación recién creada que se abre en el editor para ponerle fotos.
    @State private var editingShareJourney: APIJourney? = nil
    @State private var pendingDraft: RecommendDraft? = nil
    @State private var editingDraft: RecommendDraft? = nil
    @State private var tripsNextCursor: String? = nil
    @State private var tripsHasMore: Bool = false
    @State private var isLoadingMoreTrips: Bool = false
    /// Long-press en un trip del grid → confirmar eliminación de la publicación.
    @State private var deletePublicationTarget: APIJourney? = nil
    @State private var isLoading = true
    @State private var editingBio = false
    @State private var bioText = ""
    @State private var isSavingBio = false
    @State private var avatarCapture = false
    @State private var isUploadingAvatar = false
    @State private var showLogoutConfirm = false
    @State private var showDeleteConfirm = false
    @State private var isDeletingAccount = false
    @State private var bioSaveFailed      = false
    @State private var avatarUploadFailed = false
    @State private var buddyMe: APIBuddyMe? = nil
    @State private var destinations: [APIDestination] = []
    @State private var showBecomeBuddyConfirm = false
    @State private var isBecomingBuddy = false
    @State private var showNameSheet = false
    /// Yo · Tu perfil (tablero del 1 Dic 2026): Mis fotos | Guardados.
    @State private var profileTab = "fotos"
    @State private var viewingStatus: StatusGroup?
    @State private var creatingStatus = false
    /// El «+» abre la cámara al instante; con la foto, el formulario del estado.
    @State private var statusCamera = false
    @State private var statusPhoto: StatusPhoto?
    struct StatusPhoto: Identifiable { let id = UUID(); let data: Data }
    @ObservedObject private var saved = SavedStore.shared
    @ObservedObject private var savedProducts = SavedProductsStore.shared
    @ObservedObject private var follows = FollowStore.shared
    @State private var suggestedNameForProfile = ""
    @State private var profileSocialLoading = false
    @State private var profileSocialError: String? = nil
    // Guardia de logout: si hay apoyo activo no se puede cerrar sesión sin confirmar
    @State private var showActiveHelpLogoutAlert = false
    // Caché en memoria: evita recargar el perfil en cada cambio de tab
    @State private var lastFetchedAt: Date? = nil
    // Previene llamadas concurrentes y rapid-retries (Task restarts por cambios de layout)
    @State private var isLoadingProfile = false
    /// Segundo toque en Yo: esqueleto mientras recarga, como Inicio (Keyla, 4 Dic 2026).
    @State private var tabReloading = false
    @State private var lastFetchAttemptedAt: Date? = nil
    // Demanda sin cubrir en la zona actual — invita a postular como buddy ahí.
    @State private var unattendedCount = 0
    @State private var unattendedPlaceName = ""

    /// Push, no modal: un push dentro de este stack respeta la barra de tabs
    /// de la app; un .fullScreenCover la tapa siempre.
    @State private var navPath = NavigationPath()
    @ObservedObject private var accounts = AccountStore.shared

    var body: some View {
        NavigationStack(path: $navPath) {
            Group {
                // ── Modo negocio (prototipo local) ──
                if authState.isLoggedIn, let biz = accounts.active {
                    BusinessHomeView(
                        business: biz,
                        onLinkBusiness: { navPath.append(LinkBusinessRoute()) },
                        onSwitchAccount: { navPath.append(AccountsRoute()) },
                        onLogout: { requestLogout() }
                    )
                // ── Estado anónimo ──
                } else if !authState.isLoggedIn {
                    anonymousState
                } else if isLoading || tabReloading {
                    ProfileSkeleton()
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            // Apertura editorial
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 4) {
                                    // Mismo encabezado que Trips y Conexiones.
                                    // Como Instagram: el título abre "Tus cuentas".
                                    // La flecha siempre: «Cambiar de cuenta» también tiene «Crear o
                                    // vincular negocio» (Keyla, 2 Dic 2026).
                                    Group {
                                        NavigationLink(value: AccountsRoute()) {
                                            HStack(spacing: 6) {
                                                Text("Tu perfil")
                                                    .font(.system(size: 32, weight: .heavy)).tracking(-0.8)
                                                    .foregroundStyle(Color.verde900)
                                                    .accessibilityAddTraits(.isHeader)
                                                Image(systemName: "chevron.down")
                                                    .font(.system(size: 18, weight: .bold))
                                                    .foregroundStyle(Color.verde900)
                                                if otherUnread.count > 0 { UnreadBadge(count: otherUnread.count) }
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityHint("Cambiar de cuenta")
                                    }
                                }
                                Spacer()
                                // Ajustes en su propia pantalla (tablero «Yo · Ajustes», 1 Dic 2026):
                                // lo que antes estaba en «⋯».
                                // Sin «Compartir» en el perfil (Keyla, 4 Dic 2026).
                                NavigationLink(value: YoSettingsRoute()) {
                                    Image(systemName: "gearshape")
                                        .font(.system(size: 19, weight: .medium))
                                        .foregroundStyle(Color.verde900)
                                        .frame(width: 44, height: 44)
                                        .background(Color.white, in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Ajustes")
                            }
                            .padding(.horizontal, Spacing.edge)
                            .padding(.top, Spacing.md)

                            // Tarjeta del perfil: foto, nombre, estado, contadores y acciones.
                            profileCard
                                .padding(.horizontal, Spacing.edge)
                                .padding(.top, Spacing.md)

                            // Sin "Perfil de Buddy" ni invitaciones a ser buddy en Yo
                            // (Keyla, 20 Nov 2026: no es necesario).

                            // Visible si puede aportar (necesita la entrada) o
                            // si ya aportó (no se le esconde lo suyo aunque su
                            // verificación haya cambiado después).
                            // Usuario nuevo: lo que falta, en una sola lista (tablero
                            // «Tu perfil rediseñado», 13 Dic 2026).
                            // Sin «Completa tu perfil» (Keyla, 13 Dic 2026).

                            photosSection
                                .padding(.top, 24)

                            // «Para negocios» pasó a Ajustes (Keyla, 13 Dic 2026).
                        }
                        .padding(.bottom, Spacing.xl).safeAreaPadding(.bottom)
                    }
                    .refreshable { await loadProfile(forceRefresh: true); if profileTab == "guardados" { await saved.load() } }
                    .background(Color.lienzo.ignoresSafeArea())
                    .statusBarScrim(Color.lienzo)
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog(
                "¿Eliminar esta publicación?",
                isPresented: Binding(
                    get: { deletePublicationTarget != nil },
                    set: { if !$0 { deletePublicationTarget = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Eliminar", role: .destructive) {
                    if let t = deletePublicationTarget { deletePublication(t) }
                    deletePublicationTarget = nil
                }
                Button("Cancelar", role: .cancel) { deletePublicationTarget = nil }
            } message: {
                Text("Se quitará de tu perfil y del feed de la comunidad. No se puede deshacer.")
            }
            .confirmationDialog("¿Cerrar sesión?", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
                Button("Cerrar sesión", role: .destructive) {
                    performLogout()
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Puedes volver a entrar con tu cuenta de Google o Apple cuando quieras.")
            }
            .alert("Tienes un apoyo activo", isPresented: $showActiveHelpLogoutAlert) {
                Button("Cerrar sesión de todas formas", role: .destructive) { performLogout() }
                Button("Quedarse", role: .cancel) {}
            } message: {
                Text("Hay un buddy ayudándote ahora mismo. Si cierras sesión, puedes volver a entrar con la misma cuenta.")
            }
            .sheet(isPresented: $showNameSheet) {
                IdentitySheet(purpose: .profile,
                              suggestedName: suggestedNameForProfile,
                              startAtName: true) {
                    Task { await loadProfile(forceRefresh: true) }
                }
                .environmentObject(authState)
            }
            .confirmationDialog("¿Eliminar tu cuenta?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("Eliminar cuenta permanentemente", role: .destructive) {
                    Task { await deleteAccount() }
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Se eliminarán todos tus datos personales. Esta acción no se puede deshacer.")
            }
            .confirmationDialog("Alguien está llegando a tu ciudad.", isPresented: $showBecomeBuddyConfirm, titleVisibility: .visible) {
                Button("Ser Buddy en mi ciudad") {
                    Task { await becomeBuddy() }
                }
                Button("Ahora no", role: .cancel) {}
            } message: {
                Text("Los Buddies son personas locales que eligen estar cuando alguien llega por primera vez. Tú sabes cosas que ningún mapa puede mostrar.")
            }
            .overlay {
                if isDeletingAccount {
                    ZStack {
                        Color.black.opacity(0.4).ignoresSafeArea()
                        VStack(spacing: 16) {
                            ProgressView().tint(.white)
                            Text("Eliminando cuenta…").foregroundStyle(.white).font(BT.callout)
                        }
                    }
                }
            }
            .alert("No se pudo guardar la bio", isPresented: $bioSaveFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Tu bio no se guardó. Verifica tu conexión e inténtalo de nuevo.")
            }
            .alert("No se pudo subir la foto", isPresented: $avatarUploadFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Tu foto de perfil no se actualizó. Verifica tu conexión e inténtalo de nuevo.")
            }
            .onChange(of: router.pendingMyTrips, initial: true) { _, pending in
                guard pending else { return }
                router.pendingMyTrips = false
                navPath = NavigationPath()
                navPath.append(MyTripsRoute())
            }
            .navigationDestination(for: YoSettingsRoute.self) { _ in
                YoSettingsView(hasOtherAccounts: !accounts.businesses.isEmpty,
                               onPersonalData: { navPath.append(EditProfileRoute()) },
                               onSwitchAccount: { navPath.append(AccountsRoute()) },
                               onLogout: { requestLogout() },
                               onDelete: { showDeleteConfirm = true },
                               onInvite: (accounts.active?.isLinkedAccount ?? false) ? { inviteBusiness = accounts.active } : nil,
                               onLinkBusiness: accounts.businesses.isEmpty ? { navPath.append(LinkBusinessRoute()) } : nil)
                // Ajustes tapa a Yo: sus confirmaciones se muestran desde aquí, o no
                // aparecen (Keyla, 13 Dic 2026: «Cerrar sesión no funciona»).
                .modifier(AccountDialogs(showLogout: $showLogoutConfirm, showActiveHelp: $showActiveHelpLogoutAlert,
                                         showDelete: $showDeleteConfirm, onLogout: performLogout,
                                         onDelete: { Task { await deleteAccount() } }))
                .sheet(item: $inviteBusiness) { b in
                    InviteTeamSheet(farmId: b.id, businessName: b.name)
                        .presentationDetents([.medium, .large])
                }
                .hidesBuddyTabBar()
            }
            .navigationDestination(for: EditProfileRoute.self) { _ in
                EditProfileView(name: user?.fullName ?? "", bio: user?.bio ?? "", avatarUrl: user?.avatarUrl,
                                onAvatar: { url in user = user.map { u in var c = u; c.avatarUrl = url; return c } }) { name, bio in
                    user = user.map { u in var c = u; c.fullName = name; c.bio = bio; return c }
                }
                .hidesBuddyTabBar()
            }
            .navigationDestination(for: AccountsRoute.self) { _ in
                AccountSwitcherView(personName: user?.fullName ?? "Tú",
                                    personAvatar: user?.avatarUrl) { navPath = NavigationPath() }
                    .hidesBuddyTabBar()
            }
            .navigationDestination(for: BusinessSectionRoute.self) { r in
                BusinessProfileEditor(businessId: r.businessId,
                                      isLinked: AccountStore.shared.businesses.first { $0.id == r.businessId }?.isLinkedAccount ?? false,
                                      hasProducts: true, section: r.section)
            }
            .navigationDestination(for: BusinessLocationRoute.self) { route in
                // Horario de atención a pantalla completa (tablero «Negocio · Editar horario»).
                BusinessProfileEditor(businessId: route.businessId,
                                      isLinked: AccountStore.shared.businesses.first { $0.id == route.businessId }?.isLinkedAccount ?? true,
                                      hasProducts: true, locationId: route.locationId, startEditingHours: true)
            }
            .navigationDestination(for: BusinessPlaceRoute.self) { r in
                // Igual que tocar el lugar en Inicio, en modo edición (Keyla, 21 Nov 2026).
                BusinessPlaceScreen(route: r)
            }
            .navigationDestination(for: BusinessLocationPickRoute.self) { route in
                BusinessLocationPicker(businessId: route.businessId)
                    .hidesBuddyTabBar()
            }
            .navigationDestination(for: FincasProductRoute.self) { route in
                // «Agregar producto o servicio» abre primero «¿Qué vas a ofrecer?»
                // (tablero «1. ¿Producto o servicio?», 2 Dic 2026).
                if route.product == nil { OfferKindChoiceView(farmId: route.farmId) }
                // «Agregar presentación» es una sola pantalla en el editor
                // (tablero «Agregar presentación», 2 Dic 2026).
                else { FincasProductEditView(route: route) }
            }
            .navigationDestination(for: LinkBusinessRoute.self) { _ in
                LinkBusinessView { navPath = NavigationPath() }
                    .hidesBuddyTabBar()
            }
            .navigationDestination(for: RegisterBusinessRoute.self) { _ in
                // 3 pasos: dónde, qué ofreces, contacto (Keyla, 21 Nov 2026).
                AddBusinessFlow { navPath = NavigationPath() }
                    .hidesBuddyTabBar()
            }
            .navigationDestination(for: MyTripsRoute.self) { _ in
                TripsView(embedded: true, externalPath: $navPath)
                    .environmentObject(authState)
                    .environmentObject(routeStore)
                    .hidesBuddyTabBar()
            }
            .navigationDestination(for: APIPlaceCard.self) { place in
                PlaceDestination(card: place)
            }
            // Recomendar: el mapa del lugar abre en Fotos con "Añadir foto".
            .navigationDestination(for: MySharesRoute.self) { _ in
                MySharesView(travelerId: user?.id, onOpen: { openShare($0) },
                             onRecommend: { showRecomendarForm = true },
                             onDeleted: { id in shares.removeAll { $0.id == id } },
                             openingId: openingShareId)
            }
            .navigationDestination(for: RecommendPlaceRoute.self) { route in
                // La misma ficha que Inicio, desde el perfil y desde «Ver N»
                // (Keyla, 2 Dic 2026: reusar componentes).
                PlaceDestination(card: route.card)
            }
            .navigationDestination(for: MyRecommendationRoute.self) { r in
                MyRecommendationView(card: r.card, travelerId: user?.id,
                                     authorName: user?.fullName, authorAvatar: user?.avatarUrl,
                                     onDeleted: { id in shares.removeAll { $0.id == id } },
                                     onDateDeleted: { Task { await loadProfile(forceRefresh: true) } })
            }
            // Una visita del lugar: abre su Publicación (Keyla, 2 Dic 2026).
            .navigationDestination(for: TripPostRoute.self) { r in
                TripCommentsView(journey: r.journey, photoUrl: r.photoUrl, post: true,
                                 startAtComments: r.comments,
                                 authorName: r.authorName, authorAvatar: r.authorAvatar, spotCard: r.spotCard,
                                 ownerId: Session.travelerId)
            }
            .sheet(isPresented: $showCompartirLugar, onDismiss: {
                // El journey nace con trip_id=null y sin publicar; acá solo se
                // recarga para que el lugar aparezca en la sección. Publicarlo
                // sigue siendo cosa del editor, igual que desde Tu trip.
                // Antes solo recargaba el perfil: el lugar quedaba creado pero
                // sin fotos, así que no aparecía en "Lugares que recomiendas" y
                // parecía que no había pasado nada. Ahora se abre el editor,
                // igual que "Añadir foto" en el mapa. La recarga llega sola con
                // .journeyPublished cuando termina de subir las fotos.
                if let card = pendingRecommendPlace {
                    pendingRecommendPlace = nil
                    navPath.append(RecommendPlaceRoute(card: card))
                    return
                }
                if let d = pendingDraft { pendingDraft = nil; editingDraft = d; return }
                guard let nuevo = pendingShareJourney else { return }
                pendingShareJourney = nil
                editingShareJourney = nuevo
            }) {
                CompartirLugarSheet(onOpenPlace: { card in pendingRecommendPlace = card },
                                    onDraft: { d in pendingDraft = d }) { journey in
                    dlog("🌍 [YoView] compartido creado journey=\(journey.id)")
                    pendingShareJourney = journey
                }
            }
        }
        // Tocar Yo/Negocio otra vez vuelve a su pantalla principal (Keyla, 29 Nov 2026), como Inicio y Comunidad.
        .onChange(of: navPath.count) { _, c in AppRouter.shared.tabDepth[.yo] = c }
        .onReceive(NotificationCenter.default.publisher(for: .tabReselected)) { note in
            guard note.object as? Int == AppTab.yo.rawValue else { return }
            if !navPath.isEmpty { navPath = NavigationPath() }
            // Como Inicio: además recarga el perfil (Keyla, 4 Dic 2026).
            tabReloading = true
            Task {
                async let minimo: Void = { try? await Task.sleep(nanoseconds: 600_000_000) }()
                defer { tabReloading = false }
                await loadProfile(forceRefresh: true)
                await follows.load()
                await loadUnattendedDemand()
                if profileTab == "guardados" { await saved.load() }
                _ = await minimo
            }
        }
        .fullScreenCover(item: $editingShareJourney) { journey in
            // publishesOnSave: no hay un paso posterior de "publicar el trip";
            // guardar es lo que deja la recomendación visible.
            // Solo fotos, sin editor (Keyla, 25 Nov 2026).
            RecomendarFotosView(journey: journey)
        }
        // Del mapa: el lugar y la recomendación se crean al publicar (Keyla, 26 Nov 2026).
        .fullScreenCover(item: $editingDraft) { d in RecomendarFotosView(draft: d) }
        .fullScreenCover(isPresented: $showRecomendarForm) {
            RecomendarLugarView(firstName: user?.fullName?.split(separator: " ").first.map(String.init))
        }
        // El lugar ya se creó (CompartirLugarSheet ya cerró su propio spinner
        // al llamar onCreated), pero el editor todavía no se presenta: eso
        // pasa recién en el onDismiss de arriba, después de que la animación
        // de cierre de esa hoja termine. Sin nada acá, la pantalla de Yo
        // queda un instante sin decir nada — como si el toque no hubiera
        // hecho nada.
        .overlay {
            if pendingShareJourney != nil {
                ZStack {
                    Color.black.opacity(0.15).ignoresSafeArea()
                    ProgressView().tint(.white).scaleEffect(1.2)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: pendingShareJourney != nil)
        .task { await loadProfile() }
        .task { await follows.load() }
        .task { await loadUnattendedDemand() }
        .onReceive(NotificationCenter.default.publisher(for: .stickerUnlocked)) { _ in
            Task { await loadProfile(forceRefresh: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .journeyPublished)) { _ in
            Task { await loadProfile(forceRefresh: true) }
        }
        // forceRefresh porque el guard de 60s ignoraría la recarga: borrar una
        // foto y volver al perfil pasa en segundos.
        .onReceive(NotificationCenter.default.publisher(for: .placePhotosChanged)) { _ in
            Task { await loadProfile(forceRefresh: true) }
        }
    }

    // MARK: – Profile Header (avatar + stats)

    private var profileHeader: some View {
        HStack(alignment: .center, spacing: Spacing.lg) {
            // Avatar — tapeable para cambiar foto
            Button { avatarCapture = true } label: {
                ZStack(alignment: .bottomTrailing) {
                    Circle()
                        .fill(Color.paleSage)
                        .frame(width: 88, height: 88)
                    CachedImage(urlString: user?.avatarUrl) { img in
                        img.resizable().scaledToFill()
                            .frame(width: 88, height: 88)
                            .clipShape(Circle())
                    } placeholder: {
                        Image(systemName: "person.fill")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(Color.brand)
                            .frame(width: 88, height: 88) // ancla el placeholder al mismo tamaño
                    }
                    if isUploadingAvatar {
                        Circle().fill(.black.opacity(0.4)).frame(width: 88, height: 88)
                        ProgressView().tint(.white)
                    }
                    // Badge editar
                    ZStack {
                        Circle().fill(Color.brand).frame(width: 28, height: 28)
                            .overlay(Circle().stroke(Color.canvas, lineWidth: 2))
                        Image(systemName: "camera.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.inkInverse)
                    }
                    .offset(x: 2, y: 2)
                }
                .frame(width: 96, height: 96) // ancla el ZStack entero para que el badge no desplace el layout
            }
            .accessibilityLabel("Cambiar foto de perfil")
            .accessibilityHint("Abre el selector de fotos")
            .buttonStyle(.plain)
            // Cámara al instante, con la galería en la misma pantalla (Keyla, 26 Nov 2026).
            .photoCapture(isPresented: $avatarCapture) { datas in
                if let d = datas.first { Task { await uploadAvatar(data: d) } }
            }

            // Identidad — el nombre lidera, luego la narrativa
            VStack(alignment: .leading, spacing: 3) {
                Text(user?.fullName ?? "Tú")
                    .font(.system(.title2).weight(.bold))
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let since = user?.memberSince {
                    Text("Viajando desde \(memberSinceLabel(date: since))")
                        .font(BT.caption1)
                        .foregroundStyle(Color.inkMuted)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var statPills: [String] {
        ProfileStatPills.make(trips: journeys.count, places: shares.count, helps: buddyMe?.profile?.totalHelps)
    }

    private var metaLine: String {
        let trips = journeys.count
        let tripsLabel = trips == 1 ? "1 publicación" : "\(trips) publicaciones"
        return [tripsLabel].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: – Bio

    private var bioSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if editingBio {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    TextField("Cuéntanos algo sobre ti…", text: $bioText, axis: .vertical)
                        .font(BT.callout)
                        .foregroundStyle(Color.ink)
                        .lineLimit(3...5)
                        .padding(Spacing.sm)
                        .background(Color.surface)
                        .clipShape(RoundedRectangle(cornerRadius: Radius.sm))
                        .overlay(RoundedRectangle(cornerRadius: Radius.sm).strokeBorder(Color.brand, lineWidth: 1.5))

                    HStack(spacing: Spacing.sm) {
                        Button("Cancelar") {
                            bioText = user?.bio ?? ""
                            editingBio = false
                        }
                        .font(BT.footnote)
                        .foregroundStyle(Color.inkMuted)

                        Spacer()

                        Button {
                            saveBio()
                        } label: {
                            if isSavingBio {
                                ProgressView().scaleEffect(0.7).tint(.white)
                            } else {
                                Text("Guardar")
                                    .font(BT.footnoteBold)
                            }
                        }
                        .padding(.horizontal, Spacing.md)
                        .padding(.vertical, 7)
                        .background(Color.brand)
                        .foregroundStyle(Color.inkInverse)
                        .clipShape(Capsule())
                        .disabled(isSavingBio)
                    }
                }
            } else {
                // Toda la fila es tappeable — target ≥ 44pt
                Button {
                    bioText = user?.bio ?? ""
                    editingBio = true
                } label: {
                    HStack(alignment: .center, spacing: Spacing.sm) {
                        if let bio = user?.bio, !bio.isEmpty {
                            Text(bio)
                                .font(BT.callout)
                                .foregroundStyle(Color.ink)
                                .multilineTextAlignment(.leading)
                        } else {
                            Text("Cuéntale al mundo quién eres…")
                                .font(BT.callout)
                                .foregroundStyle(Color.inkMuted.opacity(0.7))
                        }
                        Spacer()
                        Image(systemName: "pencil")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.brand)
                            .frame(width: 32, height: 32)
                            .background(Color.sageTint, in: Circle())
                    }
                    .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 8)
                    .frame(minHeight: 52)
                    .background(Color.surface)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
                    .cardShadow()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: – Buddy row (fila única de navegación — patrón Settings.app)

    @ViewBuilder
    private var buddyRow: some View {
        if let bm = buddyMe, bm.isBuddy, let p = bm.profile {
            // IS BUDDY — fila navegable hacia BuddyProfileView
            NavigationLink {
                BuddyProfileView(profile: p, destinations: destinations) { updated in
                    buddyMe = updated
                }
            } label: {
                BuddyNavRow(profile: p, destinations: destinations)
            }
            .buttonStyle(.plain)
        }
        // Si no es buddy no se muestra nada aquí — el CTA está al fondo
    }

    // MARK: – CTA "Quiero ser Buddy" — al fondo, sin competir con el perfil

    private var becomeBuddyCTA: some View {
        Button {
            showBecomeBuddyConfirm = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "hand.raised")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.brand)
                    .frame(width: 44, height: 44)
                    .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ser Buddy en mi ciudad")
                        .font(.system(.headline).weight(.bold))
                        .foregroundStyle(Color.brand)
                    Text("Ayuda a quien llega por primera vez")
                        .font(BT.footnote)
                        .foregroundStyle(Color.inkMuted)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.brand)
                    .frame(width: 32, height: 32)
                    .background(Color.sageTint, in: Circle())
            }
            .padding(14)
            .background(Color.surface)
            .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
            .cardShadow()
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(isBecomingBuddy)
    }

    // MARK: – CTA con demanda real — reemplaza a becomeBuddyCTA cuando hay
    // solicitudes recientes sin buddy en la zona actual del usuario.

    private var unattendedDemandCTA: some View {
        Button {
            showBecomeBuddyConfirm = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.white.opacity(0.15))
                        .frame(width: 44, height: 44)
                    Image(systemName: "hand.wave.fill")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(unattendedCount == 1
                         ? "1 persona buscó un buddy en \(unattendedPlaceName)"
                         : "\(unattendedCount) personas buscaron un buddy en \(unattendedPlaceName)")
                        .font(BT.footnoteBold)
                        .foregroundStyle(.white)
                    Text("Sé el primer buddy aquí")
                        .font(BT.caption1)
                        .foregroundStyle(.white.opacity(0.75))
                }
                Spacer()
                Image(systemName: "arrow.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color.brand)
            .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
        }
        .buttonStyle(.plain)
        .disabled(isBecomingBuddy)
    }

    // MARK: – Sticker Section (colección con slots de progresión)

    private var stickerSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            sectionHeader("STICKERS", count: stickers.count)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Spacing.lg) {
                    ForEach(stickers, id: \.id) { s in
                        VStack(spacing: 6) {
                            ZStack {
                                Circle()
                                    .fill(Color.sandLight)
                                    .frame(width: 64, height: 64)
                                if let urlStr = s.stickerCatalog?.imageUrl {
                                    CachedImage(urlString: urlStr) { img in
                                        img.resizable().scaledToFill()
                                    } placeholder: {
                                        Image(systemName: "star.fill")
                                            .foregroundStyle(Color.sand)
                                            .font(.system(size: 24))
                                    }
                                    .frame(width: 64, height: 64)
                                    .clipShape(Circle())
                                } else {
                                    Image(systemName: "star.fill")
                                        .foregroundStyle(Color.sand)
                                        .font(.system(size: 24))
                                }
                            }
                            Text(s.stickerCatalog?.name ?? "Sticker")
                                .font(BT.caption1)
                                .foregroundStyle(Color.ink)
                                .lineLimit(1)
                            Text(shortDateFromDate(s.unlockedAt))
                                .font(BT.caption2)
                                .foregroundStyle(Color.inkMuted)
                        }
                        .frame(width: 72)
                    }

                    // Slots vacíos punteados — muestran que hay más por coleccionar
                    ForEach(0..<max(0, 3 - stickers.count), id: \.self) { _ in
                        Circle()
                            .strokeBorder(Color.inkMuted.opacity(0.25),
                                          style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                            .frame(width: 64, height: 64)
                            .overlay(
                                Image(systemName: "questionmark")
                                    .font(.system(size: 18, weight: .light))
                                    .foregroundStyle(Color.inkMuted.opacity(0.3))
                            )
                            .frame(width: 72, alignment: .top)
                    }
                }
                .padding(.horizontal, Spacing.edge)
            }

            Text("Cada sticker guarda un lugar que te recibió.")
                .font(BT.caption1)
                .foregroundStyle(Color.inkMuted)
                .padding(.horizontal, Spacing.edge)
        }
    }

    // MARK: – Section header (consistente entre secciones)

    @ViewBuilder
    private func sectionHeader(_ title: String, count: Int) -> some View {
        SectionTitle(title: title, count: count)
            .padding(.horizontal, Spacing.edge)
    }

    // MARK: – Contribuciones como buddy (carrusel)
    // Lugares que documentó para la comunidad. Aparte de TRIPS a propósito: son
    // aportes al catálogo, no viajes suyos, y cada uno es un sitio concreto en
    // vez de la narración de un recorrido.
    /// Recomendar un lugar no es publicar: es meterlo al catálogo que ve toda
    /// la comunidad. El backend ya lo exige —POST /places/propose rechaza si
    /// verification_status != 'approved'— y acá se refleja esa misma regla, así
    /// que nadie llega al final del flujo para recibir un error. "approved" y
    /// no isBuddy a secas: is_buddy es true con el perfil creado aunque siga
    /// pendiente de revisión.
    /// Desde 20 Nov 2026 cualquier viajero con sesión recomienda lugares (el
    /// backend acepta a todo verificado; los lugares nuevos se revisan igual).
    private var canRecommendPlaces: Bool { authState.isLoggedIn }

    private var sharesSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            ProfileSectionHeader(eyebrow: "TUS RECOMENDACIONES", title: "Lugares que recomiendas") {
                if shares.count > 1 {
                    NavigationLink(value: MySharesRoute()) { ProfileSeeAllPill(count: shares.count) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Ver los \(shares.count) lugares que recomiendas")
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                // 3 como la grilla de TRIPS, y no solo entre el "+" y su vecino:
                // una separación distinta en un único hueco se lee como error de
                // maquetado, no como intención. Con el mismo valor las dos
                // secciones del perfil se leen como una sola colección.
                HStack(alignment: .top, spacing: 12) {
                    // Siempre primero: es la acción, no un elemento más de la
                    // colección. Al final habría que arrastrar toda la lista
                    // para encontrarla, y crece con cada lugar que se suma.
                    if canRecommendPlaces { addPlaceCard }

                    // La misma tarjeta de "Cerca de ti" en Inicio (Keyla, 25 Nov 2026).
                    ForEach(shares, id: \.id) { place in
                        // Abre su Publicación directo (Keyla, 2 Dic 2026).
                        Button {
                            openShare(place)
                        } label: {
                            RecommendedPlaceTile(card: place, width: 168, loading: openingShareId == place.id)
                        }
                        .buttonStyle(.plain)
                        .modifier(RecommendationDeleteMenu(card: place, travelerId: user?.id) { id in
                            shares.removeAll { $0.id == id }
                        })
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Spacing.edge)
            }
        }
    }

    /// Card de alta, con las medidas de NearbyPlaceCard para que la fila no se
    /// desnivele. Blanca y con borde punteado: se lee como un hueco por llenar
    /// y no como un lugar más ya aportado.
    private var addPlaceCard: some View {
        Button {
            Haptic.medium()
            // Una sola pantalla: lugar, fotos y comentario (Keyla, 28 Nov 2026).
            showRecomendarForm = true
        } label: {
            // Como una tarjeta más (Keyla, 2 Dic 2026): cuadro punteado del
            // tamaño de la foto y el texto debajo, como el nombre del lugar.
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .frame(width: 168, height: 168)
                    .overlay {
                        Image(systemName: "plus").font(.system(size: 20, weight: .semibold)).foregroundStyle(Color.verde900)
                            .frame(width: 44, height: 44)
                            .background(Color.sageTint, in: Circle())
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recomendar").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                    Text("Un lugar que te gustó").font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                        .lineLimit(1)
                }
                .padding(.horizontal, 2)
            }
            .frame(width: 168, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: – Yo · Tu perfil (tablero del 1 Dic 2026)

    /// Identidad abierta, sin tarjeta (tablero «Yo · Tu perfil», 2 Dic 2026):
    /// foto con aro, nombre, desde cuándo viaja, seguidores, estado + Editar,
    /// y «Lo que más recomiendas». Los contadores y los botones grandes ya no
    /// están: Compartir subió al encabezado y Editar es una píldora.
    private var profileCard: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Identidad centrada: el aro naranja ya dice que hay estado y al
            // tocarla se ve; sin cámara ni «Agrega tu estado» (13 Dic 2026).
            ProfileIdentityHeader(
                avatarUrl: user?.avatarUrl,
                name: user?.fullName ?? "Tú",
                subtitle: user?.memberSince.map { "Viajando desde \(memberSinceLabel(date: $0))" },
                isUploading: isUploadingAvatar,
                onEmptyAvatarTap: { avatarCapture = true },
                onChangePhoto: { avatarCapture = true },
                onAddStatus: { statusCamera = true },
                statusRing: statuses.mine != nil,
                centered: true,
                statsLine: statsLine,
                onRingTap: { if let m = statuses.mine { viewingStatus = m } }
            ) {
                NavigationLink(value: EditProfileRoute()) {
                    Text("Editar perfil")
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(Color.verde900)
                    .padding(.horizontal, 18).frame(height: 40)
                    .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .photoCapture(isPresented: $avatarCapture) { datas in
                if let d = datas.first { Task { await uploadAvatar(data: d) } }
            }
            // Sin tarjeta «Tu estado» (Keyla, 13 Dic 2026): el estado se crea desde Comunidad.
        }
        .fullScreenCover(item: $viewingStatus) { g in StatusViewerView(groups: [g], startGroup: 0) }
        .fullScreenCover(isPresented: $creatingStatus) { StatusCreateView() }
        .addStatusFlow(isPresented: $statusCamera)
    }

    /// «128 seguidores · 12 recomendaciones», sin conteos en cero.
    private var statsLine: AttributedString? {
        var parts: [AttributedString] = []
        func part(_ n: Int, _ one: String, _ many: String) -> AttributedString {
            var num = AttributedString("\(n)"); num.font = .system(size: 14, weight: .bold)
            return num + AttributedString(" \(n == 1 ? one : many)")
        }
        if let f = follows.followers, f > 0 { parts.append(part(f, "seguidor", "seguidores")) }
        if !shares.isEmpty { parts.append(part(shares.count, "recomendación", "recomendaciones")) }
        guard var line = parts.first else { return nil }
        for p in parts.dropFirst() { line += AttributedString(" · ") + p }
        return line
    }

    // MARK: – Completa tu perfil

    private struct CompleteStep: Identifiable {
        let id: String; let title: String; let subtitle: String; let done: Bool
    }

    private var completeSteps: [CompleteStep] {
        [
            .init(id: "estado", title: "Comparte tu primer estado", subtitle: "Tu día con un producto o lugar", done: statuses.mine != nil),
            .init(id: "foto", title: "Agrega tu foto de perfil", subtitle: "Que tus conexiones te reconozcan", done: !(user?.avatarUrl ?? "").isEmpty),
            .init(id: "recomendar", title: "Recomienda un lugar", subtitle: "Un lugar que te gustó", done: !shares.isEmpty),
            .init(id: "publicar", title: "Comparte una foto", subtitle: "Aparece en Comunidad", done: !journeys.isEmpty),
        ]
    }

    private var completeProfileCard: some View {
        let steps = completeSteps
        let left = steps.filter { !$0.done }.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Completa tu perfil").font(.system(size: 17, weight: .heavy)).tracking(-0.3).foregroundStyle(Color.verde900)
                Spacer()
                Text(left == 1 ? "Te falta 1 paso" : "Te faltan \(left) pasos")
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(Color.success)
            }
            HStack(spacing: 4) {
                ForEach(steps) { st in
                    Capsule().fill(st.done ? Color.verde900 : Color.border).frame(height: 5)
                }
            }
            .padding(.top, 10)
            VStack(spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.element.id) { idx, st in
                    Button { doStep(st.id) } label: {
                        HStack(spacing: 12) {
                            if st.done {
                                Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(.white)
                                    .frame(width: 28, height: 28).background(Color.success, in: Circle())
                            } else {
                                Circle().strokeBorder(Color.border, lineWidth: 2).frame(width: 28, height: 28)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(st.title).font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(st.done ? Color.inkMuted : Color.verde900)
                                    .strikethrough(st.done)
                                Text(st.done ? "Listo" : st.subtitle).font(.system(size: 12.5)).foregroundStyle(Color.inkMuted)
                            }
                            Spacer(minLength: 0)
                            if !st.done {
                                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted)
                            }
                        }
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .allowsHitTesting(!st.done)
                    if idx < steps.count - 1 { Divider().overlay(Color.border.opacity(0.6)) }
                }
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 4)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 22))
    }

    private func doStep(_ id: String) {
        Haptic.light()
        switch id {
        case "estado": statusCamera = true
        case "foto": avatarCapture = true
        case "recomendar": showRecomendarForm = true
        default: tripEditorJourney = TripDraftStore.nuevoTripTarget()
        }
    }

    // MARK: – Recomendaciones (pestaña)

    private var recommendationsTab: some View {
        VStack(spacing: 10) {
            if canRecommendPlaces {
                Button { Haptic.medium(); showRecomendarForm = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "plus").font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.verde900)
                            .frame(width: 44, height: 44).background(Color.sageTint, in: Circle())
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Recomendar un lugar").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                            Text("Un negocio o lugar que te gustó").font(.system(size: 12.5)).foregroundStyle(Color.inkMuted)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            ForEach(shares, id: \.id) { place in
                Button { openShare(place) } label: { RecommendationRow(card: place) }
                    .buttonStyle(.plain)
                    .modifier(RecommendationDeleteMenu(card: place, travelerId: user?.id) { id in
                        shares.removeAll { $0.id == id }
                    })
            }
        }
        .padding(.horizontal, Spacing.edge)
    }

    /// Mis fotos | Guardados.
    private var photosSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Todo lo que compartes en pestañas (13 Dic 2026).
            SegmentedTabs(options: [.init(id: "fotos", label: "Fotos"),
                                    .init(id: "recomendaciones", label: "Recomendaciones", weight: 1.45),
                                    .init(id: "guardados", label: "Guardados", weight: 1.1)],
                          selection: $profileTab)
                .padding(.horizontal, Spacing.edge)
            if profileTab == "fotos" { tripsSection }
            else if profileTab == "recomendaciones" { recommendationsTab }
            else { YoGuardadosSection(onOpenTrip: { navPath.append(TripPostRoute(journey: $0)) }) }  // misma Publicación que Inicio (Keyla, 3 Dic 2026)
        }
    }

    // MARK: – Trips grid

    private var tripsSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {

                ProfileTripsGrid(
                    journeys: journeys,
                    hasMore: tripsHasMore,
                    // Estándar de publicaciones (Keyla, 3 Dic 2026): la misma Publicación que
                    // en Inicio, no el visor oscuro.
                    onTap: { navPath.append(TripPostRoute(journey: $0, authorName: user?.fullName, authorAvatar: user?.avatarUrl)) },
                    onDelete: { deletePublicationTarget = $0 },
                    onReachEnd: {
                        guard !isLoadingMoreTrips else { return }
                        Task { await loadMoreTrips() }
                    },
                    onAdd: {
                        Haptic.medium()
                        // "Editar publicación" reabre el borrador con sus fotos o el trip
                        // en curso (Keyla, 3 Dic 2026); "Subir foto" empieza en la cámara.
                        tripEditorJourney = TripDraftStore.nuevoTripTarget()
                    },
                    onCancelTrip: { cancelTripTarget = $0 },
                    // Todas las fotos, cargando más al bajar (Keyla, 13 Dic 2026): sin «Ver todas».
                    limit: nil
                )
                .fullScreenCover(item: $tripEditorJourney) { trip in
                    TripEditorSheet(journey: trip, initialPage: -1, isTripWorkspace: true) {
                        TripDraftStore.shared.refresh()
                        if TripDraftStore.isDraft(trip.id) { return }
                        Task { _ = try? await JourneysStore.shared.refresh(trigger: "yoEditorClosed") }
                    }
                }
                .confirmationDialog("¿Cancelar esta publicación?", isPresented: Binding(
                    get: { cancelTripTarget != nil }, set: { if !$0 { cancelTripTarget = nil } }),
                    titleVisibility: .visible) {
                    Button("Cancelar publicación", role: .destructive) {
                        guard let t = cancelTripTarget else { return }
                        cancelTripTarget = nil
                        Haptic.success()
                        // Borrador: solo existe en el teléfono.
                        if TripDraftStore.isDraft(t.id) { TripDraftStore.shared.clear(deleteFiles: true); return }
                        Task {
                            try? await APIClient.shared.cancelJourney(journeyId: t.id)
                            _ = try? await JourneysStore.shared.refresh(trigger: "cancelFromYo")
                            await MainActor.run { NotificationCenter.default.post(name: .journeyCancelled, object: t.id) }
                        }
                    }
                    Button("Volver", role: .cancel) {}
                } message: { Text("Las fotos que no publicaste se pierden.") }
        }
    }

    // MARK: – Helpers

    // Verifica si hay un apoyo activo antes de cerrar sesión.
    private func requestLogout() {
        let hasActiveHelp = ChatStore.shared.connections.contains {
            ["accepted", "active"].contains($0.match.status) && !$0.isBuddyRole
        }
        if hasActiveHelp {
            showActiveHelpLogoutAlert = true
        } else {
            showLogoutConfirm = true
        }
    }

    private func performLogout() {
        navPath = NavigationPath()
        AuthService.shared.signOut()
        // Los negocios vinculados son de esta persona: no quedan en el teléfono.
        AccountStore.shared.activeBusinessId = nil
        AccountStore.shared.businesses = []
        FincasAuth.clear()
        // El borrador de trip es de esta persona: no queda en el teléfono.
        TripDraftStore.shared.clear(deleteFiles: true)
        // `userDidLogOut` ya fue emitido por signOut(); AuthState lo escucha y
        // pone isLoggedIn = false. Limpiamos el estado local de la vista.
        user         = nil
        stickers     = []
        journeys     = []
        buddyMe      = nil
        isLoading    = true
    }

    private func deleteAccount() async {
        isDeletingAccount = true
        defer { isDeletingAccount = false }
        do {
            try await APIClient.shared.deleteAccount()
            Telemetry.forget()
            AuthService.shared.signOut()
        } catch {
            dlog("[YoView] deleteAccount error: \(error.localizedDescription)")
        }
    }

    // MARK: – Vista anónima

    private var anonymousState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Header
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Tu perfil")
                            .font(.system(.largeTitle).weight(.bold))
                            .foregroundStyle(Color.brand)
                            .accessibilityAddTraits(.isHeader)
                        Text("Tu perfil, tus viajes y tus momentos")
                            .font(BT.footnote)
                            .foregroundStyle(Color.inkMuted)
                    }
                    Spacer()
                }
                .padding(.horizontal, Spacing.edge)
                .padding(.top, Spacing.md)
                .padding(.bottom, Spacing.lg)

                // Tarjeta de invitación
                VStack(alignment: .leading, spacing: 0) {

                    // Encabezado de tarjeta
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: "person")
                            .font(.system(size: 18))
                            .foregroundStyle(Color.brand)
                            .frame(width: 44, height: 44)
                            .background(Color.paleSage, in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Tu historia viaja contigo")
                                .font(BT.footnoteBold)
                                .foregroundStyle(Color.ink)
                            Text("Crea tu perfil para que Buddy recuerde cada parte del camino.")
                                .font(BT.caption1)
                                .foregroundStyle(Color.inkMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.bottom, Spacing.lg)

                    Divider().overlay(Color.border)
                        .padding(.bottom, Spacing.lg)

                    // Beneficios
                    VStack(alignment: .leading, spacing: Spacing.md) {
                        anonymousBenefit(icon: "suitcase",
                                         title: "Tus viajes",
                                         subtitle: "Cada destino pasa a ser parte de tu historia.")
                        anonymousBenefit(icon: "camera",
                                         title: "Tus momentos",
                                         subtitle: "Las fotos y recuerdos que guardaste te siguen a donde vayas.")
                    }
                    .padding(.bottom, Spacing.md)

                    Divider().overlay(Color.border)
                        .padding(.bottom, Spacing.md)

                    Text("Continúa con")
                        .font(BT.caption1)
                        .foregroundStyle(Color.inkMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.bottom, Spacing.sm)

                    // Apple
                    SignInWithAppleButton(.signIn, onRequest: { req in
                        req.requestedScopes = [.fullName, .email]
                    }, onCompletion: { result in
                        handleProfileAppleResult(result)
                    })
                    .signInWithAppleButtonStyle(.black)
                    .frame(height: 50).clipShape(Capsule())
                    .opacity(profileSocialLoading ? 0.5 : 1)
                    .disabled(profileSocialLoading)
                    .padding(.bottom, Spacing.sm)

                    // Google
                    Button(action: { handleProfileSignIn(provider: GoogleProvider()) }) {
                        ZStack {
                            if profileSocialLoading {
                                ProgressView().progressViewStyle(.circular).tint(Color.ink)
                            } else {
                                HStack(spacing: 10) {
                                    Image("google_logo").resizable().scaledToFit()
                                        .frame(width: 20, height: 20)
                                    Text("Continuar con Google")
                                        .font(BT.footnoteBold).foregroundStyle(Color.ink)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .background(Color.canvas).clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(Color.border, lineWidth: 1))
                    }
                    .buttonStyle(.pressable)
                    .opacity(profileSocialLoading ? 0.7 : 1)
                    .disabled(profileSocialLoading)

                    if let err = profileSocialError {
                        Text(err).font(BT.caption1).foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .padding(.top, Spacing.xs)
                    }

                    Text("Al continuar confirmas que tienes **18+ años** y aceptas nuestros **términos, privacidad** y **código de conducta**")
                        .font(BT.caption1).foregroundStyle(Color.inkMuted)
                        .multilineTextAlignment(.center)
                        .padding(.top, Spacing.sm)
                }
                .padding(Spacing.lg)
                .background(Color.surface)
                .clipShape(RoundedRectangle(cornerRadius: Radius.sm))
                .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
                .padding(.horizontal, Spacing.edge)

                if Telemetry.isOn {
                    TelemetryChoiceRow()
                        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.sm))
                        .padding(.horizontal, Spacing.edge).padding(.top, Spacing.lg).padding(.bottom, 140)
                }
            }
        }
        .background(Color.canvas)
    }

    // MARK: – Inline auth (anonymousState)

    private func handleProfileAppleResult(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .failure(let err):
            let nsErr = err as NSError
            if nsErr.code != ASAuthorizationError.canceled.rawValue {
                profileSocialError = "Error con Apple."
            }
        case .success(let auth):
            guard let cred = auth.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = cred.identityToken,
                  let token = String(data: tokenData, encoding: .utf8) else {
                profileSocialError = "No se pudo leer el token de Apple."
                return
            }
            var name: String? = nil
            if let fn = cred.fullName {
                let j = [fn.givenName, fn.familyName].compactMap { $0 }
                    .joined(separator: " ").trimmingCharacters(in: .whitespaces)
                if !j.isEmpty { name = j }
            }
            handleProfileSocialSignIn(credential: IdentityCredential(
                provider: .apple, identityToken: token, email: cred.email, fullName: name
            ))
        }
    }

    private func handleProfileSignIn(provider: IdentityProvider) {
        profileSocialLoading = true; profileSocialError = nil
        Task {
            do {
                let result = try await AuthService.shared.signIn(with: provider)
                await finishProfileAuth(result)
            } catch {
                let nsErr = error as NSError
                await MainActor.run {
                    profileSocialLoading = false
                    let cancelCodes = [ASAuthorizationError.canceled.rawValue, 1]
                    if !cancelCodes.contains(nsErr.code) {
                        profileSocialError = "No se pudo iniciar sesión."
                    }
                }
            }
        }
    }

    private func handleProfileSocialSignIn(credential: IdentityCredential) {
        profileSocialLoading = true; profileSocialError = nil
        Task {
            do {
                let result = try await AuthService.shared._postToBackend(credential)
                await finishProfileAuth(result)
            } catch {
                await MainActor.run {
                    profileSocialLoading = false
                    profileSocialError = "No se pudo iniciar sesión."
                }
            }
        }
    }

    @MainActor
    private func finishProfileAuth(_ result: AuthResult) {
        profileSocialLoading = false
        let destination = AuthCoordinator.shared.handle(result)
        switch destination {
        case .home:
            authState.didAuthenticate()
            Task { await loadProfile(forceRefresh: true) }
        case .needsProfileCompletion:
            let name = result.suggestedName ?? ""
            if name.trimmingCharacters(in: .whitespaces).count >= 2 {
                Task {
                    try? await AuthService.shared.completeProfileForSocialLogin(
                        fullName: name.trimmingCharacters(in: .whitespaces)
                    )
                    authState.didAuthenticate()
                    await loadProfile(forceRefresh: true)
                }
            } else {
                suggestedNameForProfile = name
                showNameSheet = true
            }
        }
    }

    private func anonymousBenefit(icon: String, title: String, subtitle: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            // Insignia de Inicio: forest sobre pale sage.
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(Color.brand)
                .frame(width: 36, height: 36)
                .background(Color.paleSage, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(BT.footnoteBold)
                    .foregroundStyle(Color.ink)
                Text(subtitle)
                    .font(BT.caption1)
                    .foregroundStyle(Color.inkMuted)
            }
            Spacer()
        }
    }

    private func saveBio() {
        guard let userId = Session.travelerId else { return }
        isSavingBio = true
        Task {
            do {
                try await APIClient.shared.updateUserBio(travelerId: userId, bio: bioText)
                await MainActor.run {
                    user = user.map { u in var copy = u; copy.bio = bioText; return copy }
                    editingBio = false
                    isSavingBio = false
                    Haptic.success()
                }
            } catch {
                await MainActor.run { isSavingBio = false; bioSaveFailed = true }
            }
        }
    }

    private func uploadAvatar(data: Data) async {
        dlog("🖼️ [uploadAvatar] iniciando…")
        dlog("🖼️ [uploadAvatar] imagen original: \(data.count / 1024) KB")

        guard let uiImg = UIImage(data: data),
              let jpegData = uiImg.limitedToMaxDimension(400).jpegData(compressionQuality: 0.85) else {
            dlog("🖼️ [uploadAvatar] ❌ compresión JPEG falló")
            return
        }
        dlog("🖼️ [uploadAvatar] JPEG comprimido: \(jpegData.count / 1024) KB — enviando a backend…")

        await MainActor.run { isUploadingAvatar = true }
        do {
            let url = try await APIClient.shared.uploadAvatar(imageData: jpegData)
            dlog("🖼️ [uploadAvatar] ✅ \(url.suffix(60))")
            await MainActor.run {
                user = user.map { u in var copy = u; copy.avatarUrl = url; return copy }
                isUploadingAvatar = false
                Haptic.success()
            }
        } catch {
            dlog("🖼️ [uploadAvatar] ❌ \(error)")
            await MainActor.run { isUploadingAvatar = false; avatarUploadFailed = true }
        }
    }

    /// Elimina una publicación del perfil — optimista: se quita del grid al
    /// instante y el backend la despublica (cancelled + is_public=false),
    /// con lo que también desaparece del feed de la comunidad.
    /// El grid viene de /users/:id/trips: cada celda es un trip y su `id` es el
    /// id del trip, así que se borra con DELETE /trips/:id. Antes se mandaba a
    /// DELETE /journeys/:id, que respondía 404 y la publicación volvía al
    /// refrescar (Keyla, 3 Dic 2026). Si el servidor falla, vuelve al grid.
    private func deletePublication(_ journey: APIJourney) {
        guard let index = journeys.firstIndex(where: { $0.id == journey.id }) else { return }
        journeys.remove(at: index)
        Haptic.success()
        Task {
            do { try await APIClient.shared.cancelTrip(tripId: journey.tripId ?? journey.id) }
            catch {
                dlog("❌ [deletePublication] \(error)")
                await MainActor.run {
                    if !journeys.contains(where: { $0.id == journey.id }) {
                        journeys.insert(journey, at: min(index, journeys.count))
                    }
                    Haptic.error()
                }
            }
        }
    }

    /// Si el usuario no es buddy y tiene ubicación disponible, busca cuántas
    /// solicitudes recientes en su zona actual se quedaron sin buddy — para
    /// invitarlo a postular ahí mismo (unattendedDemandCTA).
    private func loadUnattendedDemand() async {
        guard buddyMe?.isBuddy != true else { return }
        guard let loc = locationService.userLocation else { return }
        do {
            let place = try await APIClient.shared.resolvePlace(
                lat: loc.coordinate.latitude, lng: loc.coordinate.longitude
            )
            guard let destinationId = place.destinationId else { return }
            let count = try await APIClient.shared.fetchUnattendedCount(destinationId: destinationId)
            guard count > 0 else { return }
            await MainActor.run {
                unattendedCount = count
                unattendedPlaceName = place.name
            }
        } catch {
            dlog("❌ [YoView] loadUnattendedDemand falló: \(error.localizedDescription)")
        }
    }

    private func loadProfile(forceRefresh: Bool = false) async {
        // Prevent concurrent calls and rapid-fire retries (SwiftUI may restart .task on layout changes)
        if !forceRefresh {
            if isLoadingProfile { return }
            if let lastAttempt = lastFetchAttemptedAt,
               Date().timeIntervalSince(lastAttempt) < 2 { return }
        }

        let tid  = TravelerService.shared.travelerId?.prefix(8) ?? "nil"
        // Solo si existe: ni siquiera el prefijo de un token va al log.
        let ttok = TravelerService.shared.token != nil ? "sí" : "no"
        let atok = AuthService.shared.accessToken != nil ? "sí" : "no"
        dlog("👤 [YoView] loadProfile — travelerId=\(tid) travelerToken=\(ttok) authToken=\(atok) hasSession=\(Session.hasSession) isVerified=\(Session.isVerified) forceRefresh=\(forceRefresh)")

        guard Session.hasSession else {
            dlog("👤 [YoView] sin sesión — saliendo")
            isLoading = false; return
        }

        // Volver a la pantalla (de un lugar, un mapa, una foto) NO recarga el
        // perfil: se movía todo cada vez (Keyla, 21 Nov 2026). Se recarga al
        // jalar hacia abajo o cuando algo cambió (publicar, iniciar sesión…),
        // que llaman con forceRefresh.
        if !forceRefresh, user != nil, lastFetchedAt != nil {
            dlog("👤 [YoView] perfil ya cargado — omitiendo recarga al volver")
            isLoading = false; return
        }

        isLoadingProfile = true
        lastFetchAttemptedAt = Date()
        defer { isLoadingProfile = false }

        if user == nil { isLoading = true }

        // ── Fase 1: header ─────────────────────────────────────────────────────
        // Carga /users/me primero y muestra el header inmediatamente.
        // El contenido inferior (stickers, trips) se carga en fase 2.
        // Retry once after a brief delay — backend may need a moment to create the user
        // record after social sign-in (Apple in particular has a propagation delay).
        dlog("👤 [YoView] fetchCurrentUser → /users/me…")
        var me: APIUser? = try? await APIClient.shared.fetchCurrentUser()
        if me == nil {
            dlog("👤 [YoView] fetchCurrentUser falló — reintentando en 1.5s…")
            try? await Task.sleep(for: .seconds(1.5))
            me = try? await APIClient.shared.fetchCurrentUser()
        }
        guard let me else {
            dlog("👤 [YoView] ❌ fetchCurrentUser falló — token inválido, sin red, o sin perfil en DB")
            isLoading = false; return
        }
        dlog("👤 [YoView] fetchCurrentUser ✅ → id=\(me.id.prefix(8)) name=\(me.fullName ?? "nil") role=\(me.role ?? "nil")")

        // Header visible: el usuario ve nombre, avatar y buddy card antes de que
        // terminen de cargar los stickers y los trips.
        user      = me
        isLoading = false

        // ── Fase 2: contenido inferior (paralelo) ──────────────────────────────
        dlog("👤 [YoView] cargando stickers/trips/buddy para id=\(me.id.prefix(8))…")
        async let stickersTask = try? APIClient.shared.fetchUserStickers(travelerId: me.id)
        async let tripsTask    = try? APIClient.shared.fetchUserTrips(travelerId: me.id)
        async let buddyTask    = try? APIClient.shared.fetchBuddyMe()
        async let destsTask    = try? APIClient.shared.fetchDestinations()
        async let sharesTask   = try? APIClient.shared.fetchUserShares(travelerId: me.id, limit: 30)

        let (s, tp, b, d, sh) = await (stickersTask, tripsTask, buddyTask, destsTask, sharesTask)
        dlog("👤 [YoView] datos cargados — stickers=\(s?.count ?? 0) shares=\(sh?.count ?? 0) trips=\(tp?.items.count ?? 0) hasMore=\(tp?.hasMore ?? false) buddy=\(b?.isBuddy == true ? "sí" : "no") isBuddy=\(b?.profile?.verificationStatus ?? "no-profile")")

        stickers        = s ?? []
        journeys        = tp?.items ?? []
        shares          = sh ?? []
        tripsNextCursor = tp?.nextCursor
        tripsHasMore    = tp?.hasMore ?? false
        buddyMe         = b
        destinations    = d ?? []
        lastFetchedAt   = Date()

        await routeStore.syncCollectedStickers(userStickers: stickers)
    }

    private func loadMoreTrips() async {
        guard tripsHasMore, !isLoadingMoreTrips, let userId = user?.id else { return }
        dlog("👤 [YoView] loadMoreTrips — cursor=\(tripsNextCursor ?? "nil")")
        isLoadingMoreTrips = true
        defer { isLoadingMoreTrips = false }
        // Con carga automática el indicador no puede quedar girando para
        // siempre: si falla o llega vacía, se deja de pedir.
        // El cursor ahora es cuántos trips ya llegaron (buddy-core, 19 Nov 2026).
        guard let page = try? await APIClient.shared.fetchUserTrips(travelerId: userId, cursor: tripsNextCursor) else {
            tripsHasMore = false
            return
        }
        let nuevos = page.items.filter { n in !journeys.contains { $0.id == n.id } }
        journeys        += nuevos
        tripsNextCursor  = page.nextCursor
        tripsHasMore     = page.hasMore && page.nextCursor != nil && !nuevos.isEmpty
        dlog("👤 [YoView] loadMoreTrips ✅ — +\(page.items.count) trips totalNow=\(journeys.count)")
    }

    /// Crea el perfil de buddy del usuario y refresca la sección.
    private func becomeBuddy() async {
        guard !isBecomingBuddy else { return }
        isBecomingBuddy = true
        defer { isBecomingBuddy = false }
        do {
            let result = try await APIClient.shared.becomeBuddy()
            await MainActor.run {
                buddyMe = result
                Haptic.success()
            }
        } catch {
            await MainActor.run { Haptic.error() }
        }
    }

    private static let memberSinceFormatter = BuddyFormat.monthYear
    private static let shortDateFormatter = BuddyFormat.dayShortMonth

    private func memberSinceLabel(date: Date) -> String {
        YoView.memberSinceFormatter.string(from: date)
    }

    private func shortDateFromDate(_ date: Date) -> String {
        YoView.shortDateFormatter.string(from: date)
    }
}

// MARK: – JOURNEY CARD (list style, kept for other views)

// MARK: – STICKER CIRCLE (legacy)

// MARK: - Trip grid cell (first memoir thumbnail)

struct TripGridCell: View {
    let journey: APIJourney
    @State private var thumbUrl: String? = nil
    @State private var localThumb: UIImage? = nil

    var body: some View {
        // Celda cuadrada: Color.clear define el layout, la imagen solo rellena
        Color.clear
            // Más alargadas, 4:5 como las tarjetas de lugar (Keyla, 25 Nov 2026).
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .overlay {
                if let img = localThumb {
                    Image(uiImage: img)
                        .resizable().scaledToFill()
                } else {
                    // La foto del post desde el primer render: CachedImage no recarga si la
                    // URL cambia después, y se quedaba con la portada de la ciudad.
                    CachedImage(urlString: thumbUrl ?? journey.pageThumbs?.first ?? journey.coverUrl ?? journey.destination?.coverUrl) { img in
                        img.resizable().scaledToFill()
                    } placeholder: {
                        LinearGradient(colors: [Color.tealDeep, Color.teal],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
            }
            // Etiqueta para los viajes privados (no publicados a la comunidad)
            .overlay(alignment: .topLeading) {
                if journey.isPublic == false {
                    HStack(spacing: 3) {
                        Image(systemName: "lock.fill").font(.system(size: 8, weight: .bold))
                        Text("Privado").font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.black.opacity(0.45), in: Capsule())
                    .padding(6)
                }
            }
        .clipped()
        .contentShape(Rectangle())
        .task {
            // Usa los datos ya cargados por el endpoint de trips — sin requests adicionales.
            // pageThumbs viene de feed_trip_json; coverUrl es el fallback del destino.
            // fetchJourneyPages solo se llama al abrir el detalle del trip, no desde la grilla.
            if let first = journey.pageThumbs?.first {
                thumbUrl = first; return
            }
            if journey.coverUrl != nil {
                thumbUrl = journey.coverUrl; return
            }
            // Fallback local — disco, sin red
            let jId = journey.id
            let img = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                let localPages = MemoirPersistence.shared.load(journeyId: jId)
                guard let filename = localPages.first?.thumbnailFileName else { return nil }
                return MemoirPersistence.shared.loadThumbnail(filename, journeyId: jId)
            }.value
            if let img { localThumb = img }
        }
    }
}

// MARK: – BuddyNavRow (fila compacta en el perfil)

private struct BuddyNavRow: View {
    let profile: APIBuddyMeProfile
    let destinations: [APIDestination]

    @State private var resolvedZoneName: String? = nil

    private var badgeLabel: String {
        switch profile.verificationStatus {
        case "approved": return "Verificado"
        case "pending":  return "En revisión"
        default:         return "Revisión"
        }
    }
    private var badgeColor: Color {
        switch profile.verificationStatus {
        case "approved": return Color.brand
        case "pending":  return Color.warningAmber
        default:         return Color.inkMuted
        }
    }
    private var sublabel: String {
        var parts: [String] = []
        if profile.verificationStatus == "approved" {
            let n = profile.totalHelps ?? 0
            parts.append(n == 1 ? "1 ayuda" : "\(n) ayudas")
        } else {
            parts.append("Verificaremos tu perfil pronto")
        }
        if let zone = resolvedZoneName { parts.append(zone) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        // Mismo patrón que "Mis trips": icono en sage, título forest, flecha sage.
        HStack(spacing: 12) {
            Image(systemName: "hand.raised")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.brand)
                .frame(width: 44, height: 44)
                .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Perfil de Buddy")
                        .font(.system(.headline).weight(.bold))
                        .foregroundStyle(Color.brand)
                    Text(badgeLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(badgeColor.opacity(0.12), in: Capsule())
                }
                Text(sublabel)
                    .font(BT.footnote)
                    .foregroundStyle(Color.inkMuted)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.brand)
                .frame(width: 32, height: 32)
                .background(Color.sageTint, in: Circle())
        }
        .padding(14)
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
        .cardShadow()
        .onAppear { resolveZone() }
    }

    private func resolveZone() {
        guard let id = profile.activeZoneIds?.first ?? profile.destinationIds?.first else { return }
        if let local = destinations.first(where: { $0.id == id }) { resolvedZoneName = local.name; return }
        if let dest = profile.destination, dest.id == id { resolvedZoneName = dest.name; return }
        Task {
            let dest = try? await APIClient.shared.fetchDestination(id: id)
            await MainActor.run { resolvedZoneName = dest?.name }
        }
    }
}

// MARK: – BuddyStatusCard (legacy — reemplazada por BuddyNavRow + BuddyProfileView)

private struct BuddyStatusCard: View {
    let profile: APIBuddyMeProfile
    let destinations: [APIDestination]  // lista inicial (puede estar vacía; el picker busca on-demand)
    let onUpdated: (APIBuddyMe) -> Void

    @State private var specialties: Set<String>
    @State private var savingSpecs  = false
    @State private var savingZone   = false
    @State private var showZonePicker = false
    // Nombre de la zona seleccionada (se resuelve al mostrar la card)
    @State private var selectedZoneName: String? = nil

    init(profile: APIBuddyMeProfile, destinations: [APIDestination], onUpdated: @escaping (APIBuddyMe) -> Void) {
        self.profile      = profile
        self.destinations = destinations
        self.onUpdated    = onUpdated
        _specialties = State(initialValue: Set(profile.specialties ?? []))
    }

    private static let specialtyOptions: [(key: String, label: String)] = [
        ("transport", "Transporte"), ("food", "Comer"),
        ("shopping", "Compras"), ("activities", "Actividades"),
        ("accommodation", "Alojamiento"), ("recommendations", "Consejos"),
    ]

    private var verificationColor: Color {
        switch profile.verificationStatus {
        case "approved": return Color.brand
        case "pending":  return Color.warningAmber
        default:         return Color.inkMuted
        }
    }
    private var verificationLabel: String {
        switch profile.verificationStatus {
        case "approved": return "Buddy verificado"
        case "pending":  return "Verificación pendiente"
        default:         return "En revisión"
        }
    }
    private var verificationIcon: String {
        switch profile.verificationStatus {
        case "approved": return "checkmark.seal.fill"
        case "pending":  return "hourglass"
        default:         return "shield"
        }
    }
    private var statusSubtitle: String {
        profile.verificationStatus == "pending"
            ? "Revisaremos tu perfil pronto"
            : "\(profile.totalHelps ?? 0) ayudas"
    }

    private var selectedZoneId: String? {
        profile.activeZoneIds?.first ?? profile.destinationIds?.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            // ── Estado ──
            HStack(spacing: 10) {
                Image(systemName: verificationIcon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(verificationColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verificationLabel)
                        .font(BT.headline)
                        .foregroundStyle(verificationColor)
                    Text(statusSubtitle)
                        .font(BT.caption1)
                        .foregroundStyle(Color.inkMuted)
                }
                Spacer()
            }
            .padding(Spacing.md)
            .background(verificationColor.opacity(0.07))
            .clipShape(RoundedRectangle(cornerRadius: 14))

            // ── En qué ayudas (especialidades editables) ──
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("EN QUÉ AYUDAS")
                        .font(BT.eyebrow).tracking(1.5)
                        .foregroundStyle(Color.inkMuted)
                    if savingSpecs { ProgressView().controlSize(.small) }
                }
                FlowLayout(spacing: 6) {
                    ForEach(BuddyStatusCard.specialtyOptions, id: \.key) { opt in
                        let on = specialties.contains(opt.key)
                        Button { toggleSpecialty(opt.key) } label: {
                            Text(opt.label)
                                .font(BT.caption1)
                                .fontWeight(on ? .semibold : .regular)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(on ? Color.teal.opacity(0.12) : Color.surface)
                                .foregroundStyle(on ? Color.teal : Color.inkMuted)
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(on ? Color.teal : Color.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // ── Mi zona — botón que abre sheet de búsqueda ──
            Button { showZonePicker = true } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(Color.teal.opacity(0.1))
                            .frame(width: 34, height: 34)
                        Image(systemName: "location.circle.fill")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Color.teal)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("MI ZONA")
                            .font(BT.caption1).tracking(1)
                            .foregroundStyle(Color.inkMuted)
                        Text(selectedZoneName ?? "Elegir dónde operas")
                            .font(BT.callout)
                            .foregroundStyle(selectedZoneName == nil ? Color.inkMuted : Color.ink)
                            .lineLimit(1)
                    }
                    Spacer()
                    if savingZone {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.inkMuted)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(Color.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.border, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(savingZone)
            .sheet(isPresented: $showZonePicker) {
                DestinationPickerSheet(selectedId: selectedZoneId) { picked in
                    Task { await saveZone(picked) }
                }
            }
        }
        .onAppear { resolveZoneName() }
        .onChange(of: profile.activeZoneIds) { _, _ in resolveZoneName() }
    }

    // Intenta resolver el nombre desde la lista local; si no está, lo busca en la API.
    private func resolveZoneName() {
        guard let id = selectedZoneId else { selectedZoneName = nil; return }
        if let local = destinations.first(where: { $0.id == id }) {
            selectedZoneName = local.name; return
        }
        if let dest = profile.destination, dest.id == id {
            selectedZoneName = dest.name; return
        }
        Task {
            let dest = try? await APIClient.shared.fetchDestination(id: id)
            await MainActor.run { selectedZoneName = dest?.name }
        }
    }

    private func toggleSpecialty(_ key: String) {
        Haptic.select()
        let previous = specialties
        if specialties.contains(key) { specialties.remove(key) } else { specialties.insert(key) }
        Task { await saveSpecialties(revertTo: previous) }
    }

    private func saveSpecialties(revertTo previous: Set<String>) async {
        savingSpecs = true
        defer { savingSpecs = false }
        do {
            let updated = try await APIClient.shared.updateBuddyMe(specialties: Array(specialties))
            onUpdated(updated)
        } catch {
            specialties = previous
            Haptic.error()
        }
    }

    private func saveZone(_ destination: APIDestination) async {
        savingZone = true
        selectedZoneName = destination.name  // optimistic
        defer { savingZone = false }
        do {
            let updated = try await APIClient.shared.updateBuddyMe(
                coverage: BuddyCoverageInput(from: destination)
            )
            onUpdated(updated)
            Haptic.success()
        } catch {
            resolveZoneName()  // revertir
            Haptic.error()
        }
    }
}

// MARK: – DestinationPickerSheet

struct DestinationPickerSheet: View {
    let selectedId: String?
    let onSelected: (APIDestination) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query    = ""
    @State private var results  : [APIDestination] = []
    @State private var total    = 0
    @State private var isLoading = false
    @State private var searchTask: Task<Void, Never>? = nil

    private let pageSize = 20

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Barra de búsqueda
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Color.inkMuted)
                        .font(.system(size: 15))
                    TextField("Buscar ciudad o destino…", text: $query)
                        .font(BT.callout)
                        .autocorrectionDisabled()
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Color.inkMuted)
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(Color.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, Spacing.edge)
                .padding(.top, Spacing.md)
                .padding(.bottom, Spacing.sm)

                Divider()

                if isLoading && results.isEmpty {
                    Spacer()
                    ProgressView().tint(Color.inkMuted)
                    Spacer()
                } else if results.isEmpty {
                    Spacer()
                    VStack(spacing: Spacing.sm) {
                        Image(systemName: "location.slash")
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(Color.inkMuted)
                        Text(query.isEmpty ? "Sin destinos disponibles" : "Sin resultados para \"\(query)\"")
                            .font(BT.callout)
                            .foregroundStyle(Color.inkMuted)
                            .multilineTextAlignment(.center)
                    }
                    Spacer()
                } else {
                    List {
                        ForEach(results) { dest in
                            Button {
                                onSelected(dest)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    ZStack {
                                        Circle().fill(Color.teal.opacity(0.1)).frame(width: 36, height: 36)
                                        Image(systemName: "location.circle.fill")
                                            .font(.system(size: 16))
                                            .foregroundStyle(Color.teal)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(dest.name)
                                            .font(BT.callout)
                                            .foregroundStyle(Color.ink)
                                        if dest.city != dest.name {
                                            Text(dest.city)
                                                .font(BT.caption1)
                                                .foregroundStyle(Color.inkMuted)
                                        }
                                    }
                                    Spacer()
                                    if dest.id == selectedId {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(Color.teal)
                                    }
                                }
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            // Carga más al llegar al final
                            .onAppear {
                                if dest.id == results.last?.id && results.count < total {
                                    loadMore()
                                }
                            }
                        }
                        if isLoading {
                            HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
                                .listRowSeparator(.hidden)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Elegir zona")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
            }
        }
        .onAppear { search() }
        .onChange(of: query) { _, _ in scheduleSearch() }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)  // debounce 300ms
            guard !Task.isCancelled else { return }
            await MainActor.run { search() }
        }
    }

    private func search() {
        Task {
            isLoading = true
            let (items, t) = (try? await APIClient.shared.searchDestinations(query: query, limit: pageSize, offset: 0)) ?? ([], 0)
            results = items
            total   = t
            isLoading = false
        }
    }

    private func loadMore() {
        guard !isLoading, results.count < total else { return }
        Task {
            isLoading = true
            let (items, t) = (try? await APIClient.shared.searchDestinations(query: query, limit: pageSize, offset: results.count)) ?? ([], total)
            results.append(contentsOf: items)
            total   = t
            isLoading = false
        }
    }
}


// MARK: – Piezas compartidas del perfil (Yo y perfil de otro viajero)
// Keyla, 19 Nov 2026: el perfil que se abre desde Comunidad debe verse igual
// que Yo. Mismas piezas en los dos lados.

/// Cifras del perfil en pastillas sage ("12 trips", "12 lugares", "9 ayudas").
struct ProfileStatPills: View {
    let items: [String]
    /// Pills en rojo de alerta (algo obligatorio falta; Keyla, 26 Nov 2026).
    var alerts: Set<String> = []
    /// Pills en ámbar: esperando algo (p. ej. revisión).
    var warnings: Set<String> = []
    var body: some View {
        HStack(spacing: 6) {
            ForEach(items, id: \.self) { t in
                let alert = alerts.contains(t)
                let warn = warnings.contains(t)
                let tint: Color = alert ? .errorRed : (warn ? .warningAmber : .brand)
                Text(t)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(alert || warn ? tint.opacity(0.14) : Color.paleSage, in: Capsule())
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.vertical, 2)
    }

    static func make(trips: Int, places: Int, helps: Int?) -> [String] {
        var out = [trips == 1 ? "1 publicación" : "\(trips) publicaciones"]
        if places > 0 { out.append(places == 1 ? "1 lugar" : "\(places) lugares") }
        if let helps, helps > 0 { out.append(helps == 1 ? "1 ayuda" : "\(helps) ayudas") }
        return out
    }
}

/// Grilla de trips publicados (3 columnas, 8 pt, esquinas 14). Carga más sola
/// al llegar al final si `onReachEnd` no es nil.
struct ProfileTripsGrid: View {
    let journeys: [APIJourney]
    var hasMore: Bool = false
    var onTap: (APIJourney) -> Void
    var onDelete: ((APIJourney) -> Void)? = nil
    var onReachEnd: (() -> Void)? = nil
    /// Para que la foto crezca desde su celda y vuelva a ella (zoom nativo, iOS 18+).
    var zoomNamespace: Namespace.ID? = nil
    /// La publicación que se ve en el visor: el perfil se desplaza detrás para
    /// tener su celda en pantalla, así al cerrar la foto vuelve a ella aunque
    /// no estuviera entre las primeras 9 (Keyla, 21 Nov 2026).
    var visibleId: String? = nil
    /// Primera celda "Nuevo trip" (abre Mis trips), como "Añadir lugar".
    var onAdd: (() -> Void)? = nil
    /// Mantener presionado "Editar trip" → "Cancelar trip" (Keyla, 28 Nov 2026).
    var onCancelTrip: ((APIJourney) -> Void)? = nil
    /// Cuántas fotos mostrar (nil = todas). Yo muestra 5 y «Ver las N fotos»
    /// (tablero «Yo · Tu perfil», 2 Dic 2026).
    var limit: Int? = nil
    /// Con un trip en curso la celda muestra su vista previa y dice "Editar trip".
    @ObservedObject private var journeysStore = JourneysStore.shared
    @ObservedObject private var draftStore = TripDraftStore.shared
    private var currentTrip: APIJourney? {
        TripDraftStore.inProgress(in: journeysStore.journeys, draft: draftStore.journeyWithPhotos)
    }

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
        ScrollViewReader { proxy in
        VStack(spacing: 0) {
            LazyVGrid(columns: columns, spacing: 8) {
                if let onAdd, let trip = currentTrip {
                    Button(action: onAdd) {
                        TripGridCell(journey: trip)
                            .overlay(alignment: .bottom) {
                                Text("Editar publicación")
                                    .font(BT.footnoteBold)
                                    .foregroundStyle(Color.inkInverse)
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(Color.brand, in: Capsule())
                                    .padding(.bottom, 10)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Editar publicación en curso")
                    .contextMenu {
                        if let onCancelTrip {
                            Button(role: .destructive) { onCancelTrip(trip) } label: {
                                Label("Cancelar publicación", systemImage: "xmark.circle")
                            }
                        }
                    }
                } else if let onAdd {
                    Button(action: onAdd) {
                        Color.clear
                            .aspectRatio(3.0 / 4.0, contentMode: .fit)
                            .overlay {
                                VStack(spacing: 8) {
                                    BuddyIcon(name: .fotos, size: 22, color: .brand)
                                        .frame(width: 44, height: 44)
                                        .background(Color.sageTint, in: Circle())
                                    Text("Subir foto")
                                        .font(BT.footnoteBold)
                                        .foregroundStyle(Color.brand)
                                }
                            }
                            .background(Color.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(Color.sage, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Subir foto")
                }
                ForEach(limit.map { Array(journeys.prefix($0)) } ?? journeys, id: \.id) { journey in
                    TripGridCell(journey: journey)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .modifier(OptionalZoomSource(id: journey.id, namespace: zoomNamespace))
                        .id(journey.id)
                        .contentShape(Rectangle())
                        .onTapGesture { Haptic.light(); onTap(journey) }
                        // VoiceOver: cada trip es un botón con nombre (prueba de accesibilidad, 1 Dic 2026).
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("Publicación en \(journey.destination?.name ?? journey.place?.name ?? "un lugar")")
                        .contextMenu {
                            if let onDelete {
                                Button(role: .destructive) { onDelete(journey) } label: {
                                    Label("Eliminar", systemImage: "trash")
                                }
                            }
                        }
                }
            }
            if limit == nil, hasMore, let onReachEnd {
                ProgressView()
                    .tint(Color.brand)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .onAppear { onReachEnd() }
            }
        }
        .padding(.horizontal, Spacing.edge)
        // Sin animación: el visor tapa la pantalla; al cerrar ya está en su lugar.
        .onChange(of: visibleId) { _, id in
            guard let id, journeys.contains(where: { $0.id == id }) else { return }
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { proxy.scrollTo(id, anchor: .center) }
        }
        }
    }
}

/// Resumen honesto del horario: agrupa días seguidos con el mismo horario.
/// Ej.: "Lun–Vie · 8:00 a. m. – 6:00 p. m. · Sáb · 9:00 a. m. – 1:00 p. m."
enum HoursSummary {
    static let short = ["Lun", "Mar", "Mié", "Jue", "Vie", "Sáb", "Dom"]

    static func time(_ minutes: Int) -> String {
        // 1440 = medianoche al cierre: se muestra 12:00 a. m., no 12:00 p. m. (Keyla, 5 Dic 2026).
        let h = (minutes / 60) % 24, m = minutes % 60
        let suffix = h < 12 ? "a. m." : "p. m."
        let h12 = h % 12 == 0 ? 12 : h % 12
        return String(format: "%d:%02d %@", h12, m, suffix)
    }

    static func text(_ days: [DayHours]) -> String {
        let sorted = days.sorted { $0.day < $1.day }
        let open = sorted.filter(\.open)
        if open.isEmpty { return "Cerrado todos los días" }
        var groups: [(Int, Int, DayHours)] = []   // (primer día, último día, horario)
        for d in sorted where d.open {
            if let last = groups.last, last.1 == d.day - 1, last.2.from == d.from, last.2.to == d.to {
                groups[groups.count - 1].1 = d.day
            } else {
                groups.append((d.day, d.day, d))
            }
        }
        if open.count == 7, groups.count == 1 { return "Todos los días · \(time(groups[0].2.from)) – \(time(groups[0].2.to))" }
        return groups.map { g in
            let days = g.0 == g.1 ? short[g.0] : "\(short[g.0])–\(short[g.1])"
            return "\(days) · \(time(g.2.from)) – \(time(g.2.to))"
        }.joined(separator: " · ")
    }
}


/// Botón "Agregar foto" con su propio estado del selector.
struct PresPhotoPicker: View {
    let onPicked: (Data) -> Void
    @State private var showCapture = false
    var body: some View {
        // Cámara al instante, con la galería en la misma pantalla (Keyla, 26 Nov 2026).
        Button { showCapture = true } label: {
            VStack(spacing: 4) {
                Image(systemName: "plus").font(.system(size: 16, weight: .semibold))
                Text("Foto").font(BT.caption1)
            }
            .foregroundStyle(Color.brand)
            .frame(width: 96, height: 96)
            .background(Color.sageTint, in: RoundedRectangle(cornerRadius: 12))
        }
        .photoCapture(isPresented: $showCapture) { datas in if let d = datas.first { onPicked(d) } }
        .accessibilityLabel("Agregar foto")
    }
}

/// ¿Se parecen dos nombres? Comparte una palabra de 3+ letras, sin tildes ni
/// palabras comunes ("Café Rosal" ~ "Finca Rosal").
enum NameMatch {
    private static let common: Set<String> = ["del", "las", "los", "the", "buddy", "prueba", "usar", "san", "santa"]
    static func words(_ s: String) -> Set<String> {
        Set(s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "es"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !common.contains($0) })
    }
    static func similar(_ a: String, _ b: String) -> Bool {
        !words(a).isDisjoint(with: words(b))
    }
}

/// El botón de volver de toda la app: círculo con chevron, como el detalle de un
/// lugar (Keyla, 21 Nov 2026: "el mismo botón en toda la app").
struct CircleBackButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: { Haptic.light(); action() }) {
            Image(systemName: "chevron.left")
                .font(.system(size: 16, weight: .bold))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(BackHitAreaStyle())
        .accessibilityLabel("Atrás")
    }
}

/// El mismo círculo de 44 pt, pero el toque cuenta hasta 12 pt alrededor (68 pt):
/// volver costaba acertar (Keyla, 4 Dic 2026). El espacio del diseño no cambia.
struct BackHitAreaStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        GlassCircleButtonStyle().makeBody(configuration: configuration).backHitArea()
    }
}

extension View {
    /// Toque 12 pt más grande alrededor de un botón volver, sin cambiar su tamaño ni el diseño.
    /// Zona de toque más grande (sin mover el diseño) y vibración ligera de iOS al tocar volver
    /// (Keyla, 4 Dic 2026). A la derecha crece menos para no tapar lo que está al lado.
    func backHitArea() -> some View {
        let pad = EdgeInsets(top: 20, leading: 20, bottom: 20, trailing: 10)
        return padding(pad).contentShape(Rectangle())
            .padding(EdgeInsets(top: -pad.top, leading: -pad.leading, bottom: -pad.bottom, trailing: -pad.trailing))
    }
}

/// Lo mismo dentro de una barra de navegación: solo el chevron (iOS lo pinta en círculo).
struct ToolbarBackButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: { Haptic.light(); action() }) {
            Image(systemName: "chevron.left").font(.system(size: 16, weight: .bold))
                .frame(width: 44, height: 44).backHitArea()
        }
        .accessibilityLabel("Atrás")
    }
}

extension APIPlaceVisit {
    /// Primera foto de la visita (la portada del feed): la lista con páginas si
    /// el servidor la manda, si no la lista simple.
    var coverPhoto: String? { photoPages?.first?.url ?? photos.first }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}


extension View {
    /// Oculta la vista sin destruirla (no ocupa espacio ni recibe toques), para
    /// que al volver a mostrarla no se cargue de nuevo.
    func keptAlive(visible: Bool) -> some View {
        self
            .frame(maxHeight: visible ? nil : 0, alignment: .top)
            .clipped()
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
    }
}


// MARK: – Panel de mi negocio (tablero, 2 Dic 2026)

enum BusinessPanelSection: String, Hashable {
    case ubicacion, descripcion, horario, entrada, lugar, visitante, etiquetas, fotos, contacto
    var title: String {
        switch self {
        case .ubicacion: return "Ubicación"
        case .descripcion: return "Descripción y categoría"
        case .horario: return "Horario"
        case .entrada: return "Entrada"
        case .lugar: return "Lugar turístico"
        case .visitante: return "Para el visitante"
        case .etiquetas: return "Etiquetas"
        case .fotos: return "Fotos"
        case .contacto: return "WhatsApp privado"
        }
    }
}

struct BusinessSectionRoute: Hashable {
    let businessId: String
    let section: BusinessPanelSection
}

/// Encabezado de las pantallas del negocio: volver, nombre del negocio y título.
struct BusinessScreenHeader: View {
    let eyebrow: String
    let title: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        HStack(spacing: 12) {
            CircleBackButton { dismiss() }
            VStack(alignment: .leading, spacing: 2) {
                if !eyebrow.isEmpty {
                    Text(eyebrow.uppercased()).font(.system(size: 11, weight: .bold)).tracking(1.2)
                        .foregroundStyle(Color.terracota600).lineLimit(1)
                }
                Text(title).font(.system(size: 24, weight: .heavy)).tracking(-0.5)
                    .foregroundStyle(Color.verde900).accessibilityAddTraits(.isHeader)
            }
        }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}


/// Puntos de progreso de un flujo por pasos (Agregar ubicación).
struct StepDots: View {
    let current: Int
    let total: Int
    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...total, id: \.self) { i in
                Capsule().fill(i <= current ? Color.verde900 : Color(red: 0xD8/255, green: 0xD6/255, blue: 0xCD/255))
                    .frame(width: 28, height: 6)
            }
        }
        .accessibilityElement().accessibilityLabel("Paso \(current) de \(total)")
    }
}

/// Esqueleto de Yo (Keyla, 3 Dic 2026): título, foto con nombre y datos,
/// botones y la cuadrícula de publicaciones, como el perfil real.
/// Misma forma que «Tu perfil» real (Keyla, 4 Dic 2026): encabezado con dos
/// botones redondos, avatar a la izquierda con nombre y chips, «Lo que más
/// recomiendas», la fila «Lugares que recomiendas», Mis fotos / Guardados y la grilla.
struct ProfileSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                SkeletonBox(cornerRadius: 8).frame(width: 170, height: 34)
                Spacer()
                SkeletonBox(cornerRadius: 22).frame(width: 44, height: 44)
                SkeletonBox(cornerRadius: 22).frame(width: 44, height: 44)
            }
            HStack(alignment: .center, spacing: 16) {
                SkeletonBox(cornerRadius: 48).frame(width: 96, height: 96)
                VStack(alignment: .leading, spacing: 8) {
                    SkeletonBox(cornerRadius: 6).frame(width: 150, height: 22)
                    SkeletonBox(cornerRadius: 4).frame(width: 160, height: 12)
                    SkeletonBox(cornerRadius: 4).frame(width: 90, height: 12)
                    HStack(spacing: 8) {
                        SkeletonBox(cornerRadius: 14).frame(width: 110, height: 28)
                        SkeletonBox(cornerRadius: 14).frame(width: 76, height: 28)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.top, 22)
            SkeletonBox(cornerRadius: 4).frame(width: 160, height: 12).padding(.top, 26)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach([190, 90, 110], id: \.self) { w in
                        SkeletonBox(cornerRadius: 16).frame(width: CGFloat(w), height: 32)
                    }
                }
                .padding(.horizontal, Spacing.edge)
            }
            .scrollDisabled(true)
            .padding(.horizontal, -Spacing.edge)
            .padding(.top, 12)
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    SkeletonBox(cornerRadius: 4).frame(width: 130, height: 10)
                    SkeletonBox(cornerRadius: 6).frame(width: 220, height: 22)
                }
                Spacer()
                SkeletonBox(cornerRadius: 17).frame(width: 74, height: 34)
            }
            .padding(.top, 30)
            // Fila horizontal como la real: en un ScrollView para no ensanchar la página.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<3, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonBox(cornerRadius: 20).frame(width: 168, height: 168)
                            SkeletonBox(cornerRadius: 4).frame(width: 120, height: 14)
                            SkeletonBox(cornerRadius: 4).frame(width: 80, height: 11)
                        }
                    }
                }
                .padding(.horizontal, Spacing.edge)
            }
            .scrollDisabled(true)
            .padding(.horizontal, -Spacing.edge)
            .padding(.top, 16)
            SkeletonBox(cornerRadius: 20).frame(height: 40).padding(.top, 26)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(0..<3, id: \.self) { _ in
                    SkeletonBox(cornerRadius: 14).aspectRatio(0.77, contentMode: .fit)
                }
            }
            .padding(.top, 14)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.edge)
        .padding(.top, Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .background(Color.canvas.ignoresSafeArea())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cargando tu perfil")
    }
}


/// Confirmaciones de Cerrar sesión y Eliminar mi cuenta, las mismas que en Yo.
private struct AccountDialogs: ViewModifier {
    @Binding var showLogout: Bool
    @Binding var showActiveHelp: Bool
    @Binding var showDelete: Bool
    let onLogout: () -> Void
    let onDelete: () -> Void

    func body(content: Content) -> some View {
        content
            .confirmationDialog("¿Cerrar sesión?", isPresented: $showLogout, titleVisibility: .visible) {
                Button("Cerrar sesión", role: .destructive) { onLogout() }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Puedes volver a entrar con tu cuenta de Google o Apple cuando quieras.")
            }
            .alert("Tienes un apoyo activo", isPresented: $showActiveHelp) {
                Button("Cerrar sesión de todas formas", role: .destructive) { onLogout() }
                Button("Quedarse", role: .cancel) {}
            } message: {
                Text("Hay un buddy ayudándote ahora mismo. Si cierras sesión, puedes volver a entrar con la misma cuenta.")
            }
            .confirmationDialog("¿Eliminar tu cuenta?", isPresented: $showDelete, titleVisibility: .visible) {
                Button("Eliminar cuenta permanentemente", role: .destructive) { onDelete() }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Se eliminarán todos tus datos personales. Esta acción no se puede deshacer.")
            }
    }
}
