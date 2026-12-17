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
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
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
                    divider; row("arrow.left.arrow.right", "Cambiar de cuenta", action: onSwitchAccount)
                    if let onInvite { divider; row("person.badge.plus", "Invitar a mi equipo", action: onInvite) }
                    divider
                    row("bell", "Notificaciones") {
                        if let u = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(u) }
                    }
                    divider
                    row("globe", "Idioma", value: "Español", action: nil)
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
    private func row(_ icon: String, _ title: String, value: String? = nil, action: (() -> Void)?) -> some View {
        let content = HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 17, weight: .regular)).frame(width: 22)
            Text(title).font(.system(size: 15, weight: .medium))
            Spacer()
            if let value { Text(value).font(.system(size: 14)).foregroundStyle(Color.inkMuted) }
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
    let onSaved: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String? = nil

    init(name: String, bio: String, onSaved: @escaping (String, String) -> Void) {
        _name = State(initialValue: name); _bio = State(initialValue: bio); self.onSaved = onSaved
    }

    private var canSave: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && !saving }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    CircleBackButton { dismiss() }
                    Text("Editar perfil").font(.system(size: 26, weight: .heavy)).foregroundStyle(Color.verde900)
                }
                field("Nombre", text: $name, placeholder: "Tu nombre", lines: 1...1)
                field("Estado", text: $bio, placeholder: "Ej. Curioseando, De paso por Villa Rica…", lines: 1...4)
                if let error { Text(error).font(.system(size: 13)).foregroundStyle(Color.errorRed) }
                Button { Task { await save() } } label: {
                    Group { if saving { ProgressView().tint(.white) } else { Text("Guardar") } }
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .background(canSave ? Color.verde900 : Color.inkMuted.opacity(0.4), in: Capsule())
                }
                .disabled(!canSave)
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 140)
        }
        .background(Color.lienzo.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private func field(_ label: String, text: Binding<String>, placeholder: String, lines: ClosedRange<Int>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted)
            TextField(placeholder, text: text, axis: .vertical).lineLimit(lines)
                .font(.system(size: 16)).foregroundStyle(Color.verde900)
                .padding(.horizontal, 16).padding(.vertical, 13)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
        }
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
            .confirmationDialog("¿Eliminar tu recomendación de \(card.name)?", isPresented: $confirm, titleVisibility: .visible) {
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
