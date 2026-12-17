import SwiftUI

// MARK: - Comunidad · Comentarios (Keyla, 1 Dic 2026)
// Tablero «Comunidad · Foto con comentarios». Se publican al instante; reportar
// (6 motivos), bloquear y borrar (quien escribió o el autor del trip). Respuestas
// de un nivel. Sin «me gusta» en comentarios. Solo cuentas con sesión escriben.

struct TripCommentsView: View {
    let journey: APIJourney
    var photoUrl: String? = nil
    /// Avisa el número de comentarios visibles (para la tarjeta).
    var onCount: ((Int) -> Void)? = nil
    /// Dentro del visor de foto (Keyla, 1 Dic 2026): solo el panel blanco, que
    /// sube desde abajo sobre la foto; sin abrir otra pantalla.
    var embedded = false
    /// Página «Comunidad · Publicación» (tablero ComunidadPost, Keyla 1 Dic 2026):
    /// barra con volver y Seguir, foto con «Ampliar», acciones, texto, comentarios.
    var post = false
    var startAtComments = false
    var onClose: (() -> Void)? = nil
    /// Autor que ya se conoce (galería del lugar): GET /journeys/:id no trae `users`
    /// ni portadas, y sin esto se veía «Viajero» y la foto cargando sin fin (2 Dic 2026).
    var authorName: String? = nil
    var authorAvatar: String? = nil
    /// Lugar ya conocido (Yo): GET /journeys/:id trae spot_id pero no `spot`.
    var spotCard: APIPlaceCard? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var sharing: ShareTarget?
    @State private var items: [APIClient.TripComment] = []
    @State private var loading = true
    @State private var text = ""
    @State private var replyTo: APIClient.TripComment? = nil
    @State private var sending = false
    /// Tocar la foto o el nombre del autor abre su perfil (Keyla, 3 Dic 2026).
    @State private var openAuthorProfile = false
    /// Autor cuando el journey no lo trae (las publicaciones propias en Yo).
    var ownerId: String? = nil
    @State private var error: String? = nil
    @State private var reporting: APIClient.TripComment? = nil
    @State private var blocking: APIClient.TripComment? = nil
    @State private var notice: String? = nil
    @FocusState private var focused: Bool
    /// Arrastre para cerrar: hacia abajo (foto, cabecera, asa) o hacia la derecha (volver).
    @State private var drag: CGSize = .zero

    private var author: String { (journey.users?.fullName ?? authorName ?? "Viajero").capitalized }
    private var avatarURL: String? { journey.users?.avatarUrl ?? authorAvatar }
    /// El autor; también el tuyo: tu perfil se abre en modo vista, como lo ven
    /// los demás (Keyla, 3 Dic 2026). nil cuando la publicación no trae autor.
    private var authorProfileId: String? { journey.users?.id ?? journey.userId ?? ownerId }
    private var place: String { journey.destination?.name ?? journey.place?.name ?? "" }

    /// Comentarios con sus respuestas debajo.
    private var ordered: [APIClient.TripComment] {
        let roots = items.filter { $0.parentId == nil }
        return roots.flatMap { r in [r] + items.filter { $0.parentId == r.id } }
    }

    private func close() { if let onClose { onClose() } else { dismiss() } }

    var body: some View {
        Group { if post { postBody } else if embedded { embeddedBody } else { fullBody } }
            .tracksScreen(.publication)
            .sheet(item: $sharing) { CompartirSheet(target: $0) }
    }

    /// Panel que sube desde abajo dentro del visor. Bajar el asa o la cabecera
    /// lo cierra; la foto sigue detrás.
    private var embeddedBody: some View {
        panel
            .frame(maxWidth: .infinity)
            .frame(height: UIScreen.main.bounds.height * 0.58)
            .background(Color.white, in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
            .offset(y: max(0, drag.height))
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { v in
                        guard !focused, v.startLocation.y < 90, v.translation.height > 0 else { return }
                        drag = CGSize(width: 0, height: v.translation.height)
                    }
                    .onEnded { v in
                        if drag.height > 110 || (drag.height > 0 && v.predictedEndTranslation.height > 260) {
                            Haptic.light(); close()
                        }
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { drag = .zero }
                    }
            )
            .task { await load() }
            .onChange(of: items.count) { _, n in onCount?(n) }
            .modifier(dialogs)
    }

    // MARK: Publicación (pantalla completa, empujada)
    @State private var showViewer = false
    /// Dónde está cada foto del post: el visor crece desde ella y vuelve a ella.
    @State private var photoFrames = PhotoFrames()
    @ObservedObject private var reactions = TripReactionStore.shared
    private static let fondo = Color.lienzo
    @State private var photoPage = 0
    private var cover: String? { photoUrl ?? journey.pageThumbs?.first ?? journey.coverUrl ?? journey.destination?.coverUrl }

    private var postBody: some View {
        VStack(spacing: 0) {
            postTopBar
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        postPhoto
                        postActions(proxy)
                        postCaption
                        postComments.id("comentarios")
                    }
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
                .task {
                    guard startAtComments else { return }
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    withAnimation { proxy.scrollTo("comentarios", anchor: .top) }
                }
            }
            input
                // La barra de pestañas flota encima: la caja va sobre ella
                // (como el chat del negocio); con teclado, pegada al teclado.
                .background(Color.white.ignoresSafeArea(edges: .bottom))
        }
        .background(Self.fondo.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        // Sin barra de pestañas en la publicación (Keyla, 1 Dic 2026).
        .hidesBuddyTabBar()
        .task { await load() }
        .onChange(of: items.count) { _, n in onCount?(n) }
        .fullScreenCover(isPresented: $showViewer) {
            var v = StoryViewerSheet(journeys: [journey], start: journey, systemDismiss: false,
                                     sourceFrame: { _, url in url.flatMap { photoFrames.source("post|\($0)") } })
            let _ = (v.startPhoto = photoPage)
            let _ = (v.landingChrome = AnyView(postTopBar))
            v
        }
        .navigationDestination(item: $openSpot) { card in PlaceDestination(card: card, source: .community) }
        .modifier(dialogs)
    }

    private var postTopBar: some View {
        HStack(spacing: 10) {
            Button { Haptic.light(); close() } label: {
                Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.verde900)
                    .frame(width: 44, height: 44).background(Color.white, in: Circle()).backHitArea()
            }
            .accessibilityLabel("Volver a Comunidad")
            Button { openAuthorProfile = true } label: {
                HStack(spacing: 10) {
                    Circle().fill(Color.paleSage).frame(width: 40, height: 40)
                        .overlay(CachedImage(urlString: avatarURL) { img in
                            img.resizable().scaledToFill().frame(width: 40, height: 40).clipShape(Circle())
                        } placeholder: { Text(String(author.prefix(1))).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.brand) })
                    VStack(alignment: .leading, spacing: 1) {
                        Text(author).font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900).lineLimit(1)
                        Text([place, RelativeAgo.text(journey.createdAt)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 12)).foregroundStyle(Color.inkMuted).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(authorProfileId != nil)
            .accessibilityHint("Abre el perfil")
            .navigationDestination(isPresented: $openAuthorProfile) {
                if let id = authorProfileId {
                    TravelerProfileView(travelerId: id, previewName: journey.users?.fullName ?? authorName,
                                        previewAvatarUrl: avatarURL)
                }
            }
            if let uid = journey.users?.id ?? journey.userId,
               uid.lowercased() != Session.travelerId?.lowercased() {
                FollowButton(travelerId: uid)
            }
        }
        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 12)
    }

    /// Foto sin franjas negras: la misma foto desenfocada rellena el fondo.
    /// Todas las fotos del post; si solo hay una, la portada.
    private var postPhotos: [String] {
        let thumbs = journey.pageThumbs ?? []
        if thumbs.count > 1 { return thumbs }
        return [cover].compactMap { $0 }
    }

    private var postPhoto: some View {
        let photos = postPhotos
        return VStack(spacing: 10) {
            TabView(selection: $photoPage) {
                ForEach(Array(photos.enumerated()), id: \.offset) { i, url in
                    Button { Haptic.light(); presentPhotoViewer { showViewer = true } } label: { photoSlide(url) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Ver foto en pantalla completa")
                        .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 470)
            // Puntos para pasar de foto (Keyla, 3 Dic 2026): solo con más de una.
            if photos.count > 1 {
                HStack(spacing: 6) {
                    ForEach(photos.indices, id: \.self) { i in
                        Circle().fill(i == photoPage ? Color.verde900 : Color.verde900.opacity(0.25))
                            .frame(width: 7, height: 7)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: photoPage)
                .accessibilityElement()
                .accessibilityLabel("Foto \(photoPage + 1) de \(photos.count)")
            }
        }
    }

    /// Foto sin franjas negras: la misma foto desenfocada rellena el fondo.
    private func photoSlide(_ url: String) -> some View {
        // El fondo va en overlay: una foto cuadrada en "fill" medía 470 de
        // ancho y corría toda la página a la izquierda (Keyla, 2 Dic 2026).
        Color.verde900
            .overlay {
                CachedImage(urlString: url) { img in
                    img.resizable().scaledToFill().blur(radius: 24).brightness(-0.12)
                } placeholder: { Color.verde900 }
            }
            .overlay {
                CachedImage(urlString: url) { img in img.resizable().scaledToFit() } placeholder: { ProgressView().tint(.white) }
                    .photoFrame("post|\(url)", in: photoFrames, fit: true)
            }
            .frame(height: 470).clipped()
    }

    private func postActions(_ proxy: ScrollViewProxy) -> some View {
        let s = reactions.state(journey)
        return HStack(spacing: 0) {
            TripReactionButtons(journey: journey, alwaysShowCount: true)
                .padding(.trailing, 6)
            Button { withAnimation { proxy.scrollTo("comentarios", anchor: .top) }; if Session.isVerified { focused = true } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "bubble.left").font(.system(size: 19, weight: .semibold))
                    Text("\(items.count)").font(.system(size: 15, weight: .bold)).monospacedDigit()
                }
                .foregroundStyle(Color.verde900).padding(.horizontal, 10).frame(height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Comentarios, \(items.count)")
            Spacer()
            Button { Haptic.select(); reactions.toggleSave(journey) } label: {
                Image(systemName: s.saved ? "bookmark.fill" : "bookmark").font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Color.verde900).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .disabled(!Session.isVerified)
            .accessibilityLabel(s.saved ? "Quitar de guardados" : "Guardar")
            Button { sharing = ShareTarget.post(journey, author: author, place: place, photo: photoUrl) } label: {
                Image(systemName: "square.and.arrow.up").font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Color.verde900).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Compartir")
        }
        .padding(.horizontal, 10).padding(.top, 6)
    }

    /// Recomendación (viene de «Recomendar»): lugar + «Lo que le gustó» + texto
    /// (diseño ComunidadRecomendacion, Keyla 2 Dic 2026).
    private var recommendation: (spot: APISpotRef, tags: [String], text: String)? {
        guard journey.tripId == nil else { return nil }
        let spot: APISpotRef
        if let s = journey.spot { spot = s }
        else if let c = spotCard, journey.spotId == nil || journey.spotId?.lowercased() == c.id.lowercased() {
            spot = APISpotRef(id: c.id, name: c.name, lat: c.lat, lng: c.lng, coverUrl: c.coverUrl, status: nil)
        } else { return nil }
        let r = PublicationText.recommendation(journey.description)
        return (spot, r.tags, r.text)
    }
    @State private var openSpot: APIPlaceCard? = nil

    @ViewBuilder private var postCaption: some View {
        if let r = recommendation { recommendationCaption(r.spot, tags: r.tags, text: r.text) } else { plainCaption }
    }

    private func recommendationCaption(_ spot: APISpotRef, tags: [String], text: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                Haptic.light()
                openSpot = spotCard ?? APIPlaceCard(id: spot.id, name: spot.name, destinationId: nil, destinationName: place.isEmpty ? nil : place,
                                        lat: spot.lat, lng: spot.lng, distanceMeters: nil,
                                        coverUrl: spot.coverUrl, coverUrls: nil, coverPhotos: nil,
                                        coverAuthorName: nil, coverAuthorAvatarUrl: nil,
                                        category: nil, photoCount: 0, isNew: false, buddyCount: 0, buddies: [])
            } label: {
                HStack(spacing: 12) {
                    Color.paleSage.frame(width: 48, height: 48)
                        .overlay(CachedImage(urlString: spot.coverUrl ?? cover) { img in img.resizable().scaledToFill() }
                                 placeholder: { LocationPin(size: 18) })
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Image(systemName: "hand.thumbsup").font(.system(size: 10, weight: .heavy))
                            Text("RECOMIENDA").font(.system(size: 10, weight: .heavy)).tracking(1)
                        }
                        .foregroundStyle(Color.terracota600)
                        Text(spot.name).font(.system(size: 15, weight: .heavy)).foregroundStyle(Color.verde900).lineLimit(1)
                        let sub = [spotCard?.category, place].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                        if !sub.isEmpty {
                            Text(sub).font(.system(size: 12)).foregroundStyle(Color.inkMuted).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.inkMuted)
                }
                .padding(.vertical, 10).padding(.leading, 10).padding(.trailing, 12)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Recomienda \(spot.name). Abrir el lugar")
            if !tags.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Lo que le gustó").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.inkMuted)
                    TagFlow(spacing: 8) {
                        ForEach(tags, id: \.self) { t in
                            HStack(spacing: 5) {
                                Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy))
                                Text(t).font(.system(size: 13, weight: .bold))
                            }
                            .foregroundStyle(Color.verde900)
                            .padding(.horizontal, 11).frame(height: 30)
                            .background(Color.salvia100, in: Capsule())
                        }
                    }
                }
            }
            if !text.isEmpty {
                Text(text).font(.system(size: 15)).lineSpacing(3).foregroundStyle(Color.verde900)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.top, 2).padding(.bottom, 20)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.border).frame(height: 1) }
    }

    @ViewBuilder private var plainCaption: some View {
        // Sin repetir el destino que ya dice la cabecera (Keyla, 2 Dic 2026; regla 13).
        let text = PublicationText.caption(title: journey.title, description: journey.description, place: place)
        let chip = PublicationText.placeChip(spot: journey.spot?.name ?? journey.place?.name, place: place)
        VStack(alignment: .leading, spacing: 10) {
            if !text.isEmpty {
                (Text(author + " ").font(.system(size: 15, weight: .bold)) + Text(text).font(.system(size: 15)))
                    .foregroundColor(Color.verde900).fixedSize(horizontal: false, vertical: true)
            }
            // Lugares etiquetados en «Etiqueta un lugar» (Keyla, 3 Dic 2026);
            // si no hay, el lugar del post.
            let tags = (journey.spotNames ?? []).isEmpty ? [chip].compactMap { $0 } : (journey.spotNames ?? [])
            if !tags.isEmpty {
                TagFlow(spacing: 8) {
                    ForEach(tags, id: \.self) { t in
                        HStack(spacing: 8) {
                            LocationPin(size: 15)
                            Text(t)
                                .font(.system(size: 13, weight: .bold)).foregroundStyle(Color.verde900).lineLimit(1)
                        }
                        .padding(.leading, 10).padding(.trailing, 12).frame(height: 36)
                        .background(Color.white, in: Capsule())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.top, 2).padding(.bottom, 18)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.border).frame(height: 1) }
    }

    private var postComments: some View {
        VStack(alignment: .leading, spacing: 14) {
            (Text("Comentarios ").font(.system(size: 18, weight: .heavy)).foregroundColor(Color.verde900)
             + Text("· \(items.count)").font(.system(size: 18, weight: .semibold)).foregroundColor(Color.inkMuted))
            if loading && items.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 10)
            } else if items.isEmpty {
                emptyComments
            }
            ForEach(ordered) { c in row(c) }
            if let notice { Text(notice).font(.system(size: 13)).foregroundStyle(Color.inkMuted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.top, 18)
    }

    /// Sin comentarios: invita con ideas que llenan la caja de texto.
    private var emptyComments: some View {
        VStack(spacing: 6) {
            Image(systemName: "bubble.left").font(.system(size: 19, weight: .semibold)).foregroundStyle(Color.verde900)
                .frame(width: 44, height: 44).background(Color.salvia100, in: Circle())
            Text("Aún no hay comentarios").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
            Text(Session.isVerified ? "Sé la primera persona en comentar. Toca una idea o escribe la tuya." : "Inicia sesión para comentar.")
                .font(.system(size: 13)).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
            if Session.isVerified {
                TagFlow(spacing: 8) {
                    ForEach(["¡Qué buen lugar!", "¿Cómo llego?", "Quiero ir"], id: \.self) { idea in
                        Button { Haptic.select(); text = idea; focused = true } label: {
                            Text(idea).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.verde900)
                                .padding(.horizontal, 12).frame(height: 34)
                                .background(Self.fondo, in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18).padding(.horizontal, 16)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
    }

    private var fullBody: some View {
        VStack(spacing: 0) {
            header
            Color.arena.frame(height: 200)
                .overlay(CachedImage(urlString: photoUrl ?? journey.pageThumbs?.first ?? journey.coverUrl) { img in
                    img.resizable().scaledToFill() } placeholder: { Color.arena })
                .clipped()
                .onTapGesture { close() }
                .accessibilityLabel("Volver a la foto completa")
            panel
        }
        .background(Color.black.ignoresSafeArea())
        .offset(x: max(0, drag.width), y: max(0, drag.height))
        .simultaneousGesture(closeDrag)
        .presentationBackground(.clear)
        .onChange(of: items.count) { _, n in onCount?(n) }
        .task { await load() }
        .modifier(dialogs)
    }

    /// Reportar y bloquear: los mismos avisos en las dos formas.
    private var dialogs: some ViewModifier { Dialogs(view: self) }
    private struct Dialogs: ViewModifier {
        let view: TripCommentsView
        func body(content: Content) -> some View {
            content
        .confirmationDialog("Reportar comentario", isPresented: Binding(get: { view.reporting != nil }, set: { if !$0 { view.reporting = nil } }),
                            titleVisibility: .visible) {
            ForEach(TripCommentsView.reasons, id: \.0) { r in
                Button(r.1) { if let c = view.reporting { Task { await view.report(c, reason: r.0) } } }
            }
        } message: { Text("Lo revisamos en Buddy. La persona no sabrá quién reportó.") }
        .confirmationDialog("¿Bloquear a \(view.blocking?.author.fullName ?? "esta persona")?",
                            isPresented: Binding(get: { view.blocking != nil }, set: { if !$0 { view.blocking = nil } }),
                            titleVisibility: .visible) {
            Button("Bloquear", role: .destructive) { if let c = view.blocking { Task { await view.block(c) } } }
        } message: { Text("No verás sus comentarios y no podrá comentar tus publicaciones.") }
        }
    }

    /// Buenas prácticas de la app: bajar o deslizar a la derecha cierra; si no
    /// llega al umbral vuelve a su sitio. Con el teclado abierto no hace nada.
    private var closeDrag: some Gesture {
        DragGesture(minimumDistance: 18)
            .onChanged { v in
                guard !focused else { return }
                let t = v.translation
                if abs(t.width) > abs(t.height) { drag = CGSize(width: t.width, height: 0) }
                else if v.startLocation.y < 330 { drag = CGSize(width: 0, height: t.height) }
            }
            .onEnded { v in
                let shouldClose = drag.width > 110 || drag.height > 130
                    || v.predictedEndTranslation.width > 260 || (drag.height > 0 && v.predictedEndTranslation.height > 300)
                if shouldClose { Haptic.light(); close() }
                else { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { drag = .zero } }
            }
    }

    private static let reasons: [(String, String)] = [
        ("spam", "Spam o publicidad"), ("harassment", "Acoso o insultos"),
        ("inappropriate_content", "Contenido inapropiado"), ("fake_profile", "Perfil falso"),
        ("safety_concern", "Me preocupa la seguridad"), ("other", "Otro motivo"),
    ]

    private var header: some View {
        HStack(spacing: 10) {
            Circle().fill(Color.paleSage).frame(width: 40, height: 40)
                .overlay(CachedImage(urlString: avatarURL) { img in
                    img.resizable().scaledToFill().frame(width: 40, height: 40).clipShape(Circle())
                } placeholder: { Text(String(author.prefix(1))).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.brand) })
            VStack(alignment: .leading, spacing: 1) {
                Text(author).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                Text([place, RelativeAgo.text(journey.createdAt)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
            Button { close() } label: {
                Image(systemName: "xmark").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(.white.opacity(0.16), in: Circle())
            }
            .accessibilityLabel("Cerrar")
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var panel: some View {
        VStack(spacing: 0) {
            Capsule().fill(Color.border).frame(width: 40, height: 5).padding(.top, 10)
                .frame(maxWidth: .infinity).frame(height: 24).contentShape(Rectangle())
                .onTapGesture { close() }
                .accessibilityLabel("Bajar comentarios").accessibilityAddTraits(.isButton)
            HStack {
                (Text("Comentarios ").font(.system(size: 18, weight: .heavy)).foregroundColor(Color.verde900)
                 + Text("· \(items.count)").font(.system(size: 18, weight: .medium)).foregroundColor(Color.inkMuted))
                Spacer()
                TripReactionButtons(journey: journey)
            }
            .padding(.horizontal, 20).padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    caption
                    if loading && items.isEmpty {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 20)
                    } else if items.isEmpty {
                        Text("Sé el primero en comentar.").font(.system(size: 14)).foregroundStyle(Color.inkMuted)
                    }
                    ForEach(ordered) { c in row(c) }
                    if let notice {
                        Text(notice).font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.bottom, 20)
            }
            input
        }
        .background(Color.white, in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
        .ignoresSafeArea(edges: .bottom)
    }

    @ViewBuilder private var caption: some View {
        let text = PublicationText.caption(title: journey.title, description: journey.description, place: place)
        if !text.isEmpty || !(journey.spotNames ?? []).isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                (Text(author + " ").font(.system(size: 14, weight: .semibold))
                 + Text(text).font(.system(size: 14)))
                    .foregroundColor(Color.verde900)
                if let tags = journey.spotNames, !tags.isEmpty {
                    TagFlow(spacing: 8) {
                        ForEach(tags, id: \.self) { t in
                            HStack(spacing: 6) { LocationPin(size: 14); Text(t) }.font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.verde900).padding(.horizontal, 12).frame(height: 32)
                                .background(Color.hueso, in: Capsule())
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 14)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.border).frame(height: 1) }
        }
    }

    private func row(_ c: APIClient.TripComment) -> some View {
        let name = (c.author.fullName ?? "Viajero").capitalized
        return HStack(alignment: .top, spacing: 10) {
            Circle().fill(Color.terracotta).frame(width: 32, height: 32)
                .overlay(CachedImage(urlString: c.author.avatarUrl) { img in
                    img.resizable().scaledToFill().frame(width: 32, height: 32).clipShape(Circle())
                } placeholder: { Text(String(name.prefix(1))).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white) })
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.verde900)
                    if c.isTripAuthor {
                        Text("Autor").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.verde900)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.salvia100, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                Text(c.body).font(.system(size: 14)).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    Text(Self.ago(c.createdAt)).font(.system(size: 12)).foregroundStyle(Color.inkMuted)
                    if Session.isVerified {
                        Text("·").foregroundStyle(Color.inkMuted)
                        Button("Responder") { replyTo = c; focused = true }
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.inkMuted)
                    }
                }
            }
            Spacer(minLength: 0)
            if Session.isVerified { menu(c) }
        }
        .padding(.leading, c.parentId == nil ? 0 : 42)
    }

    private func menu(_ c: APIClient.TripComment) -> some View {
        Menu {
            if c.canDelete {
                Button(role: .destructive) { Task { await remove(c) } } label: { Label("Borrar", systemImage: "trash") }
            }
            if c.author.id.lowercased() != Session.travelerId?.lowercased() {
                Button { reporting = c } label: { Label("Reportar", systemImage: "flag") }
                Button(role: .destructive) { blocking = c } label: { Label("Bloquear", systemImage: "hand.raised") }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.inkMuted)
                .frame(width: 32, height: 32)
        }
        .accessibilityLabel("Opciones del comentario")
    }

    @ViewBuilder private var input: some View {
        VStack(spacing: 6) {
            if let r = replyTo {
                HStack {
                    Text("Respondiendo a \((r.author.fullName ?? "Viajero").capitalized)").font(.system(size: 12)).foregroundStyle(Color.inkMuted)
                    Spacer()
                    Button("Cancelar") { replyTo = nil }.font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.verde900)
                }
            }
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(Color.errorRed).frame(maxWidth: .infinity, alignment: .leading) }
            if Session.isVerified {
                HStack(spacing: 6) {
                    TextField("Escribe un comentario", text: $text, axis: .vertical)
                        .lineLimit(1...4).font(.system(size: 15)).focused($focused)
                        .onChange(of: text) { _, t in if t.count > 500 { text = String(t.prefix(500)) } }
                    Button { Task { await send() } } label: {
                        Group { if sending { ProgressView().tint(.white) } else { Image(systemName: "arrow.up").font(.system(size: 15, weight: .bold)) } }
                            .foregroundStyle(.white).frame(width: 34, height: 34).background(Color.verde900, in: Circle())
                    }
                    .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Enviar comentario")
                }
                .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 5)
                .background(Color.hueso, in: RoundedRectangle(cornerRadius: 22))
            } else {
                Text("Inicia sesión para comentar").font(.system(size: 14)).foregroundStyle(Color.inkMuted)
                    .frame(maxWidth: .infinity).frame(height: 44)
            }
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 30)
        .background(Color.white)
        .overlay(alignment: .top) { Rectangle().fill(Color.border).frame(height: 1) }
    }

    // MARK: Acciones
    private func load() async {
        loading = true
        if let list = try? await APIClient.shared.fetchTripComments(tripId: journey.id) { items = list }
        loading = false
    }

    private func send() async {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        sending = true; error = nil
        defer { sending = false }
        do {
            try await APIClient.shared.postTripComment(tripId: journey.id, body: body, parentId: replyTo?.id)
            text = ""; replyTo = nil; Haptic.success()
            await load()
        } catch {
            self.error = error is URLError ? "No se pudo enviar. Revisa tu conexión." : "No se pudo enviar. Intenta de nuevo."
        }
    }

    private func remove(_ c: APIClient.TripComment) async {
        let before = items
        items.removeAll { $0.id == c.id || $0.parentId == c.id }
        do { try await APIClient.shared.deleteTripComment(id: c.id) } catch { items = before; notice = "No se pudo borrar." }
    }

    private func report(_ c: APIClient.TripComment, reason: String) async {
        reporting = nil
        do { try await APIClient.shared.reportTripComment(id: c.id, reason: reason); notice = "Gracias. Lo revisaremos." }
        catch { notice = "No se pudo enviar el reporte." }
    }

    private func block(_ c: APIClient.TripComment) async {
        blocking = nil
        do {
            try await APIClient.shared.blockTraveler(id: c.author.id)
            items.removeAll { $0.author.id == c.author.id }
            notice = "Bloqueaste a \((c.author.fullName ?? "esta persona").capitalized)."
        } catch { notice = "No se pudo bloquear." }
    }

    private static func ago(_ iso: String) -> String {
        BuddyFormat.isoAgo(iso)
    }
}

/// Abre «Comunidad · Publicación» desde una foto de Comunidad.
struct TripPostRoute: Hashable, Identifiable {
    let journey: APIJourney
    var comments = false
    /// Foto y autor ya conocidos (galería del lugar), por si el trip llega sin ellos.
    var photoUrl: String? = nil
    var authorName: String? = nil
    var authorAvatar: String? = nil
    var spotCard: APIPlaceCard? = nil
    var id: String { journey.id + (comments ? "#c" : "") }
}

/// Textos de una publicación sin repetir el destino (Keyla, 2 Dic 2026; regla 13:
/// el destino ya está en la cabecera, "Villa Rica · Hoy"). Fuera de la vista para
/// poder probarlo (PublicationTextTests).
enum PublicationText {
    static func same(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    /// Pie: título y descripción; el título se omite cuando es el mismo destino de la cabecera.
    static func caption(title: String?, description: String?, place: String) -> String {
        let t = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let d = description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return [same(t, place) ? "" : t, d].filter { !$0.isEmpty }.joined(separator: ". ")
    }

    /// Etiqueta de lugar: solo un lugar más preciso que el destino de la cabecera; nil si no lo hay.
    /// Texto de una recomendación: primera línea = etiquetas elegidas
    /// («Tranquilo · Bien ubicado»), el resto = comentario.
    static func recommendation(_ description: String?) -> (tags: [String], text: String) {
        let d = description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lines = d.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let first = lines.first ?? ""
        let parts = first.components(separatedBy: " · ").map { $0.trimmingCharacters(in: .whitespaces) }
        let known = Set(RecomendarLugarView.tags)
        guard !first.isEmpty, parts.allSatisfy({ known.contains($0) }) else { return ([], d) }
        let rest = lines.count > 1 ? lines[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return (parts, rest)
    }

    static func placeChip(spot: String?, place: String) -> String? {
        guard let s = spot?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, !same(s, place) else { return nil }
        return s
    }
}
