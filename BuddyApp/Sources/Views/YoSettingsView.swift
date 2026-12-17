import SwiftUI
import PhotosUI
import AuthenticationServices
import CoreLocation
import MapKit

// MARK: – Yo · Ajustes y Editar perfil (tableros del 1 Dic 2026)

struct YoSettingsRoute: Hashable {}
struct EditProfileRoute: Hashable {}

struct YoSettingsView: View {
    let hasOtherAccounts: Bool
    let onPersonalData: () -> Void
    let onSwitchAccount: () -> Void
    let onLogout: () -> Void
    let onDelete: () -> Void
    /// En una cuenta de negocio vinculada: «Invitar a mi equipo» (antes en el «⋯»).
    var onInvite: (() -> Void)? = nil
    /// Sin negocios vinculados: «¿Tienes un negocio en Villa Rica?» (antes en Yo, 13 Dic 2026).
    var onLinkBusiness: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    /// Mensajes sin leer en las OTRAS cuentas, en «Cambiar de cuenta» (Keyla, 6 Dic 2026).
    @ObservedObject private var otherUnread = OtherAccountsUnread.shared
    private static let fondo = Color.lienzo
    private static let linea = Color.lineaSuave

    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return b.isEmpty ? v : "\(v) (\(b))"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 12) {
                    Button { Haptic.light(); dismiss() } label: {
                        Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.verde900)
                            .frame(width: 44, height: 44).background(Color.white, in: Circle()).backHitArea()
                    }
                    .accessibilityLabel("Volver al perfil")
                    Text("Ajustes").font(.system(size: 26, weight: .heavy)).foregroundStyle(Color.verde900)
                        .accessibilityAddTraits(.isHeader)
                }
                group("TU CUENTA") {
                    row("person", "Datos personales", action: onPersonalData)
                    divider; row("arrow.left.arrow.right", "Cambiar de cuenta", badge: otherUnread.count, action: onSwitchAccount)
                    if let onInvite { divider; row("person.badge.plus", "Invitar a mi equipo", action: onInvite) }
                    divider
                    row("bell", "Notificaciones") {
                        if let u = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(u) }
                    }
                    divider
                    row("globe", "Idioma", value: "Español", action: nil)
                }
                if let onLinkBusiness {
                    group("PARA NEGOCIOS") {
                        Button { Haptic.light(); onLinkBusiness() } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "storefront").font(.system(size: 17)).frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("¿Tienes un negocio en Villa Rica?").font(.system(size: 15, weight: .semibold))
                                    Text("Publícalo en Buddy para que los viajeros te encuentren y te escriban.")
                                        .font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text("Crear o vincular negocio").font(.system(size: 14, weight: .bold))
                                        .foregroundStyle(Color.terracotta).padding(.top, 4)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted)
                            }
                            .foregroundStyle(Color.verde900)
                            .padding(16).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if Telemetry.isOn { group("PRIVACIDAD") { TelemetryChoiceRow() } }
                Button { Haptic.light(); onLogout() } label: {
                    Label("Cerrar sesión", systemImage: "rectangle.portrait.and.arrow.right")
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.verde900)
                        .frame(maxWidth: .infinity).frame(height: 52)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
                }
                .buttonStyle(.plain)
                VStack(spacing: 4) {
                    Button(role: .destructive) { Haptic.medium(); onDelete() } label: {
                        Label("Eliminar mi cuenta", systemImage: "trash")
                            .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color(red: 0xB3/255, green: 0x26/255, blue: 0x1E/255))
                            .frame(height: 44).padding(.horizontal, 12)
                    }
                    Text("Borra tu perfil, tus fotos y tus recomendaciones. Te pediremos confirmar antes.")
                        .font(.system(size: 12)).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
                        .frame(maxWidth: 280)
                }
                .frame(maxWidth: .infinity)
                Text("Buddy · versión \(version)").font(.system(size: 12)).foregroundStyle(Color(red: 0x6B/255, green: 0x74/255, blue: 0x6F/255))
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 140)
        }
        .tracksScreen(.settings)
        .background(Self.fondo.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task { await otherUnread.refresh() }
    }

    private var divider: some View { Rectangle().fill(Self.linea).frame(height: 1) }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11, weight: .bold)).tracking(1.2).foregroundStyle(Color.terracota600).padding(.leading, 4)
            VStack(spacing: 0) { content() }
                .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    @ViewBuilder
    private func row(_ icon: String, _ title: String, value: String? = nil, badge: Int = 0, action: (() -> Void)?) -> some View {
        let content = HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 17, weight: .regular)).frame(width: 22)
            Text(title).font(.system(size: 15, weight: .medium))
            Spacer()
            if let value { Text(value).font(.system(size: 14)).foregroundStyle(Color.inkMuted) }
            if badge > 0 { UnreadBadge(count: badge) }
            if action != nil { Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted) }
        }
        .foregroundStyle(Color.verde900)
        .padding(.horizontal, 16).frame(minHeight: 52)
        .contentShape(Rectangle())
        if let action {
            Button { Haptic.select(); action() } label: { content }.buttonStyle(.plain)
        } else {
            content.accessibilityElement(children: .combine)
        }
    }
}

/// Editar perfil / Datos personales: nombre y estado.
struct EditProfileView: View {
    @State var name: String
    @State var bio: String
    @State private var avatarUrl: String?
    /// Foto nueva ya subida: Yo la muestra al volver.
    let onAvatar: (String) -> Void
    let onSaved: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String? = nil
    @State private var photoMenu = false
    @State private var capture = false
    @State private var uploading = false
    @State private var localPhoto: UIImage?

    init(name: String, bio: String, avatarUrl: String? = nil, onAvatar: @escaping (String) -> Void = { _ in },
         onSaved: @escaping (String, String) -> Void) {
        _name = State(initialValue: name); _bio = State(initialValue: bio); _avatarUrl = State(initialValue: avatarUrl)
        self.onAvatar = onAvatar; self.onSaved = onSaved
    }

    private var canSave: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && !saving }

    // Como Instagram (Keyla, 13 Dic 2026): la foto arriba con «Cambiar foto» y
    // los datos en filas con el nombre del campo a la izquierda.
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    CircleBackButton { dismiss() }
                    Text("Editar perfil").font(.system(size: 26, weight: .heavy)).foregroundStyle(Color.verde900)
                }
                photoSection.padding(.top, 18)
                VStack(spacing: 0) {
                    row("Nombre", text: $name, placeholder: "Tu nombre", lines: 1...1)
                    Divider().overlay(Color.pista).padding(.leading, 112)
                    row("Bio", text: $bio, placeholder: "Ej. De paso por Villa Rica", lines: 1...4)
                }
                .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                .padding(.top, 22)
                if let error { Text(error).font(.system(size: 13)).foregroundStyle(Color.errorRed).padding(.top, 12) }
                Button { Task { await save() } } label: {
                    Group { if saving { ProgressView().tint(.white) } else { Text("Guardar") } }
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .background(canSave ? Color.verde900 : Color.inkMuted.opacity(0.4), in: Capsule())
                }
                .disabled(!canSave).padding(.top, 22)
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 140)
        }
        .background(Color.lienzo.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .confirmationDialog("Foto de perfil", isPresented: $photoMenu, titleVisibility: .hidden) {
            Button(avatarUrl == nil && localPhoto == nil ? "Agregar foto de perfil" : "Cambiar foto de perfil") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { capture = true }
            }
            Button("Cancelar", role: .cancel) {}
        }
        .photoCapture(isPresented: $capture, maxCount: 1) { datas in
            if let d = datas.first { Task { await upload(d) } }
        }
    }

    private var photoSection: some View {
        Button { Haptic.light(); photoMenu = true } label: {
            VStack(spacing: 10) {
                ZStack {
                    if let localPhoto {
                        Image(uiImage: localPhoto).resizable().scaledToFill()
                    } else {
                        CachedImage(urlString: avatarUrl) { img in img.resizable().scaledToFill() } placeholder: {
                            Text(String(name.prefix(1)).uppercased()).font(.system(size: 36, weight: .semibold))
                                .foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.verde900)
                        }
                    }
                    if uploading { Color.black.opacity(0.35); ProgressView().tint(.white) }
                }
                .frame(width: 96, height: 96).clipShape(Circle())
                Text(avatarUrl == nil && localPhoto == nil ? "Agregar foto" : "Cambiar foto")
                    .font(.system(size: 15, weight: .bold)).foregroundStyle(Color.terracotta)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .disabled(uploading)
        .accessibilityLabel(avatarUrl == nil ? "Agregar foto de perfil" : "Cambiar foto de perfil")
    }

    private func row(_ label: String, text: Binding<String>, placeholder: String, lines: ClosedRange<Int>) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.verde900)
                .padding(.top, 1)
                .frame(width: 80, alignment: .leading)
            TextField(placeholder, text: text, axis: .vertical).lineLimit(lines)
                .font(.system(size: 16)).foregroundStyle(Color.verde900)
        }
        .padding(.horizontal, 16).padding(.vertical, 15)
    }

    private func upload(_ data: Data) async {
        guard let img = UIImage(data: data), let jpeg = img.limitedToMaxDimension(400).jpegData(compressionQuality: 0.85) else { return }
        localPhoto = img; uploading = true; error = nil
        do {
            let url = try await APIClient.shared.uploadAvatar(imageData: jpeg)
            avatarUrl = url; onAvatar(url); Haptic.success()
        } catch {
            localPhoto = nil
            self.error = "No se pudo cambiar la foto. Revisa tu conexión e intenta de nuevo."
        }
        uploading = false
    }

    private func save() async {
        guard let id = Session.travelerId else { return }
        saving = true; error = nil
        defer { saving = false }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = bio.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await AuthService.shared.completeProfileForSocialLogin(fullName: n)
            try await APIClient.shared.updateUserBio(travelerId: id, bio: b)
            onSaved(n, b)
            Haptic.success()
            dismiss()
        } catch {
            self.error = "No se pudo guardar. Revisa tu conexión e intenta de nuevo."
        }
    }
}


// MARK: – Lugares que recomiendas (tablero «Yo · Tu perfil», 2 Dic 2026)

/// Tarjeta del tablero: foto cuadrada, nombre y categoría.
struct RecommendedPlaceTile: View {
    let card: APIPlaceCard
    var width: CGFloat? = 168
    var loading = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.paleSage
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    CachedImage(urlString: card.coverUrl) { img in
                        img.resizable().scaledToFill()
                    } placeholder: {
                        Image(systemName: "mappin.and.ellipse").font(.system(size: 22)).foregroundStyle(Color.brand)
                    }
                }
                .overlay {
                    // Abriendo su Publicación (Yo y «Ver N»).
                    if loading {
                        ZStack {
                            Color.black.opacity(0.25)
                            ProgressView().tint(.white).controlSize(.large)
                        }
                        .accessibilityLabel("Abriendo publicación")
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(card.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900).lineLimit(1)
                if let c = card.category, !c.isEmpty {
                    Text(c).font(.system(size: 13)).foregroundStyle(Color.inkMuted).lineLimit(1)
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct MySharesRoute: Hashable {}

/// «Ver N» (tablero «Yo · Lugares que recomiendas (Ver 12)», 2 Dic 2026):
/// filtros por categoría, «Recomendar» y los lugares agrupados por ciudad.
struct MySharesView: View {
    let travelerId: String?
    var onOpen: (APIPlaceCard) -> Void
    var onRecommend: () -> Void = {}
    var onDeleted: (String) -> Void = { _ in }
    /// Lugar cuya Publicación se está abriendo (indicador en su tarjeta).
    var openingId: String? = nil
    /// false: lugares de otra persona (sin Recomendar ni borrar; 3 Dic 2026).
    var isMine = true
    @State private var items: [APIPlaceCard] = []
    @State private var loaded = false
    @State private var filter: String? = nil
    @Environment(\.dismiss) private var dismiss

    private var categories: [String] {
        var count: [String: Int] = [:]
        for p in items { if let c = p.category, !c.isEmpty { count[c, default: 0] += 1 } }
        return count.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    /// Ciudades en el orden en que aparecen (la más reciente primero).
    private var groups: [(city: String, places: [APIPlaceCard])] {
        let shown = items.filter { filter == nil || $0.category == filter }
        var order: [String] = []
        var byCity: [String: [APIPlaceCard]] = [:]
        for p in shown {
            let city = (p.destinationName?.isEmpty == false ? p.destinationName : nil) ?? "Otros lugares"
            if byCity[city] == nil { order.append(city) }
            byCity[city, default: []].append(p)
        }
        return order.map { ($0, byCity[$0]!) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 14) {
                    Button { Haptic.light(); dismiss() } label: {
                        Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.verde900)
                            .frame(width: 44, height: 44).background(Color.white, in: Circle()).backHitArea()
                    }
                    .accessibilityLabel("Volver")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isMine ? "TUS RECOMENDACIONES" : "RECOMENDACIONES").font(.system(size: 11, weight: .bold)).tracking(1.2)
                            .foregroundStyle(Color.terracota600)
                        Text(isMine ? "Lugares que recomiendas" : "Lugares que recomienda").font(.system(size: 24, weight: .heavy)).tracking(-0.5)
                            .foregroundStyle(Color.verde900).accessibilityAddTraits(.isHeader)
                    }
                }

                if categories.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            chip("Todos", selected: filter == nil) { filter = nil }
                            ForEach(categories, id: \.self) { c in
                                chip(c, selected: filter == c) { filter = c }
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                    .padding(.horizontal, -20)
                }

                if isMine { Button { Haptic.medium(); onRecommend() } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "plus").font(.system(size: 20, weight: .semibold)).foregroundStyle(Color.verde900)
                            .frame(width: 48, height: 48).background(Color.paleSage, in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Recomendar").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                            Text("Un lugar que te gustó").font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain) }

                if !loaded {
                    ProgressView().tint(Color.inkMuted).frame(maxWidth: .infinity).padding(.top, 40)
                } else {
                    ForEach(groups, id: \.city) { g in
                        VStack(alignment: .leading, spacing: 12) {
                            Text(g.city).font(.system(size: 18, weight: .heavy)).foregroundStyle(Color.verde900)
                                .accessibilityAddTraits(.isHeader)
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], alignment: .leading, spacing: 16) {
                                ForEach(g.places, id: \.id) { p in
                                    Button { onOpen(p) } label: { RecommendedPlaceTile(card: p, width: nil, loading: openingId == p.id) }
                                        .buttonStyle(.plain)
                                        .modifier(RecommendationDeleteMenu(card: p, travelerId: isMine ? travelerId : nil) { id in
                                            items.removeAll { $0.id == id }
                                            onDeleted(id)
                                        })
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 140)
        }
        .background(Color.lienzo.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task {
            guard let travelerId else { loaded = true; return }
            items = (try? await APIClient.shared.fetchUserShares(travelerId: travelerId, limit: 30)) ?? []
            loaded = true
        }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptic.select(); action() } label: {
            Text(title).font(.system(size: 13, weight: selected ? .bold : .semibold))
                .lineLimit(1).fixedSize()
                .foregroundStyle(selected ? Color.white : Color.verde900)
                .padding(.horizontal, 14).frame(height: 36)
                .background(selected ? Color.verde900 : Color.white, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: – Eliminar una recomendación (Keyla, 2 Dic 2026)

extension APIClient {
    /// Quita la recomendación de un lugar: cancela todas MIS publicaciones de
    /// ese lugar (DELETE /journeys/:id, que las deja `cancelled` y privadas).
    /// /users/:id/shares solo cuenta las completadas y públicas, así que el
    /// lugar sale del perfil sin tocar el lugar en sí.
    func deleteMyRecommendation(spotId: String, travelerId: String) async throws {
        let g = try await fetchSpotGallery(spotId: spotId, travelerId: travelerId, limit: 50)
        let ids = Set(g.visits.filter { $0.travelerId == travelerId }.map(\.journeyId))
        for id in ids { try await cancelJourney(journeyId: id) }
        dlog("🗑️ [APIClient] recomendación eliminada spot=\(spotId.prefix(8)) publicaciones=\(ids.count)")
    }
}

/// Mantener presionada la tarjeta de un lugar recomendado abre «Eliminar
/// recomendación», con confirmación. Mismo menú en Yo y en «Ver N».
struct RecommendationDeleteMenu: ViewModifier {
    let card: APIPlaceCard
    let travelerId: String?
    var onDeleted: (String) -> Void
    /// Para abrir la confirmación desde un botón ⋯ (Tu recomendación) además del menú al mantener.
    var ask: Binding<Bool>? = nil
    @State private var confirm = false
    @State private var failed = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                if travelerId != nil {
                    Button(role: .destructive) { confirm = true } label: {
                        Label("Eliminar", systemImage: "trash")
                    }
                }
            }
            .confirmationDialog("¿Eliminar tu recomendación de \(card.name)?", isPresented: ask ?? $confirm, titleVisibility: .visible) {
                Button("Eliminar", role: .destructive) {
                    guard let travelerId else { return }
                    Task {
                        do {
                            try await APIClient.shared.deleteMyRecommendation(spotId: card.id, travelerId: travelerId)
                            Haptic.medium()
                            onDeleted(card.id)
                        } catch { failed = true }
                    }
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Se quitarán tus fotos y tu comentario de este lugar.")
            }
            .alert("No se pudo eliminar", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Revisa tu conexión e inténtalo de nuevo.")
            }
    }
}


// MARK: – Yo · Tu recomendación (tablero «Yo · Tu recomendación (Moali)», Keyla, 4 Dic 2026)

struct MyRecommendationRoute: Hashable { let card: APIPlaceCard }

/// Lo que abre una tarjeta de «Lugares que recomiendas»: el lugar arriba y una
/// entrada por cada visita, la más reciente primero. Cada entrada abre la misma
/// Publicación de siempre (estándar de Publicación).
struct MyRecommendationView: View {
    let card: APIPlaceCard
    let travelerId: String?
    var authorName: String? = nil
    var authorAvatar: String? = nil
    var onDeleted: (String) -> Void = { _ in }
    /// Se borró una fecha y quedan otras: Yo recarga el orden y la portada
    /// sin tener que deslizar para actualizar (Keyla, 4 Dic 2026).
    var onDateDeleted: () -> Void = {}
    /// false: la recomendación de otra persona, desde su perfil. Misma pantalla,
    /// sin «Eliminar» (Keyla, 13 Dic 2026).
    var isMine = true
    @State private var openPost: TripPostRoute?

    @Environment(\.dismiss) private var dismiss
    @State private var visits: [APIPlaceVisit] = []
    @State private var journeys: [String: APIJourney] = [:]
    @State private var loading = true
    @State private var visitToDelete: APIPlaceVisit?
    @State private var deleteFailed = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                CircleBackButton { dismiss() }
                    .foregroundStyle(Color.verde900).background(Color.white, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(isMine ? "TU RECOMENDACIÓN" : "RECOMENDACIÓN DE \((authorName ?? "").split(separator: " ").first.map(String.init)?.uppercased() ?? "")")
                        .font(.system(size: 11, weight: .bold)).tracking(1.2)
                        .foregroundStyle(Color(hex: "A8521F"))
                    Text(card.name).font(.system(size: 24, weight: .heavy)).tracking(-0.5)
                        .foregroundStyle(Color.verde900).lineLimit(1).truncationMode(.tail)
                    // Sin «Ver ficha» (Keyla, 4 Dic 2026): solo categoría y ciudad.
                    let sub = [card.category, card.destinationName].compactMap { $0?.nonEmpty }.joined(separator: " · ")
                    if !sub.isEmpty {
                        // Con el ícono de la categoría, como en las tarjetas (Keyla, 13 Dic 2026).
                        HStack(spacing: 5) {
                            CategoryGlyph(category: HomeRowsView.categoryName(card), size: 14, color: .inkMuted)
                            Text(sub).font(.system(size: 13)).foregroundStyle(Color.inkMuted).lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
        ScrollView {
            Group {
                if loading && visits.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(visits.enumerated()), id: \.element.id) { i, v in entry(v, first: i == 0) }
                    }
                }
            }
            .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 24)
        }
        }
        .background(Color.lienzo.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .edgeSwipeBack { dismiss() }
        .confirmationDialog("¿Eliminar tu recomendación de esta fecha?", isPresented: Binding(get: { visitToDelete != nil }, set: { if !$0 { visitToDelete = nil } }), titleVisibility: .visible) {
            Button("Eliminar", role: .destructive) { if let v = visitToDelete { Task { await deleteVisit(v) } } }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Se quitarán las fotos y el comentario de esa fecha. Las otras fechas se quedan.")
        }
        .alert("No se pudo eliminar", isPresented: $deleteFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Revisa tu conexión e inténtalo de nuevo.")
        }
        .navigationDestination(item: $openPost) { r in
            TripCommentsView(journey: r.journey, photoUrl: r.photoUrl, post: true,
                             startAtComments: r.comments,
                             authorName: r.authorName, authorAvatar: r.authorAvatar, spotCard: r.spotCard,
                             ownerId: isMine ? Session.travelerId : nil)
        }
        .task { await load() }
    }

    /// El lugar: la misma ficha que Inicio con «Ver ficha».
    private var placeCard: some View {
        NavigationLink(value: card) {
            VStack(spacing: 0) {
                Color.paleSage.frame(height: 170)
                    .overlay {
                        CachedImage(urlString: visits.first?.photos.first ?? card.coverUrl) { img in
                            img.resizable().scaledToFill()
                        } placeholder: {
                            Image(systemName: "mappin.and.ellipse").font(.system(size: 22)).foregroundStyle(Color.brand)
                        }
                    }
                    .clipped()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("RECOMIENDAS", systemImage: "hand.thumbsup").font(.system(size: 10, weight: .heavy)).tracking(1)
                            .foregroundStyle(Color.terracota600)
                        Text(card.name).font(.system(size: 18, weight: .heavy)).foregroundStyle(Color.verde900).lineLimit(2)
                        let sub = [card.category, card.destinationName].compactMap { $0?.nonEmpty }.joined(separator: " · ")
                        if !sub.isEmpty { Text(sub).font(.system(size: 13)).foregroundStyle(Color.inkMuted) }
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 2) {
                        Text("Ver ficha").font(.system(size: 13, weight: .bold))
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(Color.verde900)
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
            }
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.pressable)
    }

    private func entry(_ v: APIPlaceVisit, first: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 4) {
                Circle().fill(first ? Color(hex: "E8894E") : Color(hex: "BDBBB2")).frame(width: 12, height: 12)
                Rectangle().fill(Color(hex: "E4E2DA")).frame(width: 2).frame(maxHeight: .infinity)
            }
            .frame(width: 14).padding(.top, 6)
            .accessibilityHidden(true)
            let j = journeys[v.journeyId]
            let body = VStack(alignment: .leading, spacing: 10) {
                if let d = v.createdAt {
                    Text(d.formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: "es_PE"))))
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(Color.inkMuted)
                }
                // Texto y «Lo que le gustó», separados igual que en la Publicación.
                let r = PublicationText.recommendation(j?.description)
                if let text = r.text.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty {
                    Text(text).font(.system(size: 15)).foregroundStyle(Color.verde900).lineSpacing(3)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                if !r.tags.isEmpty {
                    TagFlow(spacing: 6) {
                        ForEach(r.tags, id: \.self) { t in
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
                if !v.photos.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(v.photos.prefix(4).enumerated()), id: \.offset) { _, url in
                            Color.paleSage.frame(width: 64, height: 64)
                                .overlay { CachedImage(urlString: url) { $0.resizable().scaledToFill() } placeholder: { EmptyView() } }
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.bottom, 12)
            Group {
            if let j {
                // La misma Publicación de siempre.
                // Abre la Publicación desde esta pantalla: funciona igual desde Yo y
                // desde el perfil de otra persona (Keyla, 13 Dic 2026).
                Button {
                    openPost = TripPostRoute(journey: j, photoUrl: v.photos.first,
                                             authorName: authorName, authorAvatar: authorAvatar, spotCard: card)
                } label: { body }
                    .buttonStyle(.pressable)
            } else {
                body
            }
            }
            .contextMenu {
                // Mantener presionada la fecha: «Eliminar» (Keyla, 4 Dic 2026: sin ⋯).
                if travelerId != nil && isMine {
                    Button(role: .destructive) { visitToDelete = v } label: { Label("Eliminar", systemImage: "trash") }
                }
            }
        }
    }

    private func deleteVisit(_ v: APIPlaceVisit) async {
        visitToDelete = nil
        do {
            try await APIClient.shared.cancelJourney(journeyId: v.journeyId)
            Haptic.medium()
            withAnimation { visits.removeAll { $0.journeyId == v.journeyId } }
            if visits.isEmpty { onDeleted(card.id); dismiss() } else { onDateDeleted() }
        } catch { deleteFailed = true }
    }

    private func load() async {
        defer { loading = false }
        guard let travelerId,
              let g = try? await APIClient.shared.fetchSpotGallery(spotId: card.id, travelerId: travelerId) else { return }
        let mine = g.visits.filter { $0.travelerId == nil || $0.travelerId == travelerId }
            .sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
        visits = mine
        await withTaskGroup(of: (String, APIJourney?).self) { group in
            for v in mine { group.addTask { (v.journeyId, try? await APIClient.shared.fetchJourney(id: v.journeyId)) } }
            for await (id, j) in group { if let j { journeys[id] = j } }
        }
    }
}

/// Nota informativa verde (reglas, privacidad): la misma de los editores de Negocio.
struct InfoNote: View {
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle").buddyFont(16).foregroundStyle(Color.verde900).accessibilityHidden(true)
            Text(text).buddyFont(13).foregroundStyle(Color.verde900).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: "E3ECE4"), in: RoundedRectangle(cornerRadius: 16))
    }
}
