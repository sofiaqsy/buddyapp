import SwiftUI

// MARK: – Piezas del perfil compartidas (Keyla, 3 Dic 2026)
//
// Yo · Tu perfil y el perfil de otra persona (Comunidad, al tocar su nombre) usan
// las mismas piezas: encabezado con foto, nombre y estado; «Lo que más recomienda»;
// el título de sección con «Ver N». Las tarjetas de lugares (RecommendedPlaceTile)
// y la grilla de fotos (ProfileTripsGrid) ya eran compartidas.

/// Foto con aro, nombre, desde cuándo viaja, seguidores y una fila de acciones
/// (en Yo: estado + Editar; en otra persona: estado + Seguir).
/// Tocar la foto la abre en grande; sin foto llama a `onEmptyAvatarTap`.
struct ProfileIdentityHeader<Actions: View>: View {
    let avatarUrl: String?
    let name: String
    /// Línea bajo el nombre ("Viajando desde julio 2026" o "Buddy en Villa Rica").
    var subtitle: String?
    /// nil: no se muestra (el servidor solo lo envía para el propio perfil).
    var followers: Int?
    var isUploading = false
    var onEmptyAvatarTap: (() -> Void)? = nil
    /// Insignia de cámara sobre la foto (solo en Yo).
    var onChangePhoto: (() -> Void)? = nil
    /// El «+» sobre la foto agrega un estado nuevo (Keyla, 13 Dic 2026).
    var onAddStatus: (() -> Void)? = nil
    /// Aro naranja: tiene un estado activo (Estados, 12 Dic 2026).
    var statusRing = false
    /// Tu perfil rediseñado (13 Dic 2026): identidad centrada, sin cámara,
    /// inicial sobre verde y una línea de conteos sin ceros.
    var centered = false
    /// Línea de conteos, ya sin ceros («128 seguidores · 12 recomendaciones»).
    var statsLine: AttributedString? = nil
    /// Con estado activo, tocar la foto abre el estado.
    var onRingTap: (() -> Void)? = nil
    @ViewBuilder var actions: () -> Actions

    @State private var viewer = false
    @State private var photoMenu = false
    private var hasPhoto: Bool { !(avatarUrl ?? "").isEmpty }

    var body: some View {
        if centered { centeredBody } else { rowBody }
    }

    private func afterMenu(_ action: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { action() }
    }

    private var centeredBody: some View {
        VStack(spacing: 6) {
            Button {
                // Un menú con todo lo de la foto: ver estado, ver foto y cambiarla
                // o agregarla (Keyla, 13 Dic 2026). Sin nada que elegir, directo.
                if !statusRing && !hasPhoto, let onEmptyAvatarTap { onEmptyAvatarTap() }
                else { photoMenu = true }
            } label: {
                CachedImage(urlString: avatarUrl) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: 34, weight: .heavy)).foregroundStyle(Color.lienzo)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.verde900)
                }
                .frame(width: 89, height: 89).clipShape(Circle())
                .padding(4)
                .overlay { Circle().strokeBorder(statusRing ? Color.terracotta : .clear, lineWidth: 3) }
                .overlay { if isUploading { Circle().fill(.black.opacity(0.4)); ProgressView().tint(.white) } }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(hasPhoto ? "Foto de perfil, opciones" : "Agregar foto de perfil")
            .overlay(alignment: .bottomTrailing) {
                if let onAddStatus {
                    // «+»: un estado nuevo, aunque ya tengas uno. La foto se cambia
                    // tocándola o en Editar perfil.
                    Button { Haptic.light(); onAddStatus() } label: {
                        // Más grande y con un área de toque amplia: fácil de acertar.
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .heavy)).foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.verde900, in: Circle())
                            .overlay(Circle().stroke(Color.canvas, lineWidth: 3))
                            .padding(12).contentShape(Circle()).padding(-12)
                    }
                    .buttonStyle(.plain)
                    .offset(x: -2, y: -2)
                    .accessibilityLabel("Agregar un estado")
                } else if onChangePhoto != nil || onEmptyAvatarTap != nil {
                    // Pista visible: la foto se puede cambiar.
                    Image(systemName: hasPhoto ? "pencil" : "plus")
                        .font(.system(size: 12, weight: .heavy)).foregroundStyle(Color.verde900)
                        .frame(width: 30, height: 30)
                        .background(Color.white, in: Circle())
                        .overlay(Circle().stroke(Color.canvas, lineWidth: 3))
                        .offset(x: -2, y: -2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .confirmationDialog("Foto de perfil", isPresented: $photoMenu, titleVisibility: .hidden) {
                // Cada opción abre otra pantalla: se espera a que el menú se cierre.
                if statusRing, let onRingTap { Button(onAddStatus == nil ? "Ver estado" : "Ver tu estado") { afterMenu(onRingTap) } }
                if hasPhoto { Button("Ver foto") { afterMenu { viewer = true } } }
                // Sin «Cambiar foto de perfil» (Keyla, 13 Dic 2026): se cambia en Editar perfil.
                if !hasPhoto, let change = onChangePhoto ?? onEmptyAvatarTap {
                    Button("Agregar foto de perfil") { afterMenu(change) }
                }
                Button("Cancelar", role: .cancel) {}
            }
            .fullScreenCover(isPresented: $viewer) { PlacePhotoViewer(photos: [avatarUrl ?? ""], inicial: 0) }

            Text(name).font(.system(size: 24, weight: .heavy)).tracking(-0.5)
                .foregroundStyle(Color.verde900).lineLimit(1).minimumScaleFactor(0.8)
                .padding(.top, 6)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).font(.system(size: 14)).foregroundStyle(Color.inkMuted)
            }
            if let statsLine {
                Text(statsLine).font(.system(size: 14)).foregroundStyle(Color.verde900)
            }
            actions().padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    private var rowBody: some View {
        HStack(spacing: 16) {
            Button {
                if hasPhoto { viewer = true } else { onEmptyAvatarTap?() }
            } label: {
                CachedImage(urlString: avatarUrl) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: 34, weight: .semibold)).foregroundStyle(Color.brand)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paleSage)
                }
                .frame(width: 96, height: 96).clipShape(Circle())
                .padding(statusRing ? 4 : 0)
                .overlay { if statusRing { Circle().strokeBorder(Color.terracotta, lineWidth: 3) } }
                .overlay { if isUploading { Circle().fill(.black.opacity(0.4)); ProgressView().tint(.white) } }
            }
            .buttonStyle(.plain)
            .disabled(!hasPhoto && onEmptyAvatarTap == nil)
            .accessibilityLabel(hasPhoto ? "Ver foto de perfil" : "Agregar foto de perfil")
            .overlay(alignment: .bottomTrailing) {
                if let onChangePhoto {
                    Button(action: onChangePhoto) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 13, weight: .bold)).foregroundStyle(Color.verde900)
                            .frame(width: 32, height: 32)
                            .background(Color.white, in: Circle())
                            .overlay(Circle().stroke(Color.canvas, lineWidth: 3))
                    }
                    .buttonStyle(.plain)
                    .offset(x: 2, y: 2)
                    .accessibilityLabel("Cambiar foto de perfil")
                }
            }
            .fullScreenCover(isPresented: $viewer) { PlacePhotoViewer(photos: [avatarUrl ?? ""], inicial: 0) }

            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 24, weight: .heavy)).tracking(-0.5)
                    .foregroundStyle(Color.verde900).lineLimit(1).minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                }
                if let n = followers {
                    Text("\(n) \(n == 1 ? "seguidor" : "seguidores")")
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(Color.verde900)
                }
                actions().padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
    }
}

/// La píldora de estado ("Curioseando"), la misma en los dos perfiles.
struct ProfileStatusPill: View {
    let text: String
    var body: some View {
        Text(text).lineLimit(1)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Color(red: 0x8A/255, green: 0x3F/255, blue: 0x14/255))
            .padding(.horizontal, 11).frame(height: 28)
            .background(Color(red: 0xFB/255, green: 0xE7/255, blue: 0xDA/255), in: Capsule())
    }
}

/// «Lo que más recomienda(s)»: las 3 categorías que más se repiten.
struct ProfileTopCategoriesRow: View {
    let title: String
    let shares: [APIPlaceCard]

    static func top(_ shares: [APIPlaceCard]) -> [String] {
        var count: [String: Int] = [:]
        for p in shares { if let c = p.category, !c.isEmpty { count[c, default: 0] += 1 } }
        return count.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3).map(\.key)
    }

    var body: some View {
        let cats = Self.top(shares)
        if !cats.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 13, weight: .bold)).foregroundStyle(Color.inkMuted)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(cats, id: \.self) { c in
                            Text(c).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.verde900)
                                .lineLimit(1).fixedSize()
                                .padding(.horizontal, 12).frame(height: 32)
                                .background(Color.white, in: Capsule())
                        }
                    }
                    .padding(.horizontal, Spacing.edge)
                }
                .padding(.horizontal, -Spacing.edge)
            }
        }
    }
}

/// Antetítulo terracota + título, con algo a la derecha (la píldora «Ver N»).
struct ProfileSectionHeader<Trailing: View>: View {
    var eyebrow: String?
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                if let eyebrow {
                    Text(eyebrow).font(.system(size: 11, weight: .bold)).tracking(1.2).foregroundStyle(Color.terracota600)
                }
                Text(title).font(.system(size: 20, weight: .heavy)).foregroundStyle(Color.verde900)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, Spacing.edge)
    }
}

/// La píldora «Ver N ›».
struct ProfileSeeAllPill: View {
    let count: Int
    var body: some View {
        HStack(spacing: 4) {
            Text("Ver \(count)")
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
        }
        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.verde900)
        .padding(.horizontal, 12).frame(height: 34)
        .background(Color.pildora, in: Capsule())
    }
}

/// Una recomendación en «Tu perfil»: foto, punto de color (verde = negocio,
/// naranja = lugar turístico), tu frase y cuántas veces fuiste (13 Dic 2026).
struct RecommendationRow: View {
    let card: APIPlaceCard

    private var isTourist: Bool { HomeRowsView.touristCategories.contains(HomeRowsView.categoryName(card)) }
    private var quote: String? {
        let t = PublicationText.recommendation(card.recommendationText).text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CachedImage(urlString: card.coverUrl) { img in img.resizable().scaledToFill() } placeholder: { Color.arena }
                .frame(width: 84, height: 96).clipShape(RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    // Ícono de la categoría, no un punto (Keyla, 13 Dic 2026).
                    CategoryGlyph(category: HomeRowsView.categoryName(card), size: 14, color: .inkMuted)
                    Text([card.category, card.destinationName].compactMap { $0 }.joined(separator: " · "))
                        .lineLimit(1)
                }
                .font(.system(size: 12)).foregroundStyle(Color.inkMuted)
                Text(card.name).font(.system(size: 16, weight: .bold)).foregroundStyle(Color.verde900).lineLimit(1)
                if let quote {
                    Text("«\(quote)»").font(.system(size: 13)).foregroundStyle(Color.inkMuted).lineLimit(2)
                }
                Spacer(minLength: 0)
                if let n = card.visitCount, n > 0 {
                    Text(n == 1 ? "1 visita" : "\(n) visitas").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.verde900)
                }
            }
            .padding(.top, 2)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 96)
        .padding(10)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        .contentShape(Rectangle())
    }
}
