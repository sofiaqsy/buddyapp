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
    @ViewBuilder var actions: () -> Actions

    @State private var viewer = false
    private var hasPhoto: Bool { !(avatarUrl ?? "").isEmpty }

    var body: some View {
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
