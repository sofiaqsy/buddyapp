import SwiftUI
import PhotosUI
import AuthenticationServices
import CoreLocation
import MapKit

// MARK: – PROTOTIPO: modo negocio (Keyla, 19 Nov 2026)
// Solo para entender el flujo. NO está integrado con fincas: los negocios y
// productos se guardan en este teléfono (UserDefaults). Cuando se integre,
// AccountStore leerá y escribirá en fincas y esto se reemplaza.

struct ProtoProduct: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var name: String
    var price: Double
    var soldOut = false
}

struct ProtoBusiness: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var name: String
    var category: String
    var contact: String
    var products: [ProtoProduct] = []
    // Perfil del negocio en Buddy (Keyla, 20 Nov 2026). Opcionales para leer
    // lo ya guardado antes de existir estos campos.
    var hours: [DayHours]? = nil
    var photoFiles: [String]? = nil
    var videoFiles: [String]? = nil
    var about: String? = nil
    var locations: [BusinessLocation]? = nil
    /// Solicitud enviada, esperando aprobación (aún no es negocio vinculado).
    var pending: Bool? = nil

    /// Lo que se muestra bajo el nombre: sin nombrar a Apartalo (Keyla, 20 Nov 2026).
    /// Negocio ya aprobado y vinculado (sus productos viven en el servidor).
    var isLinkedAccount: Bool {
        pending != true && UUID(uuidString: id) != nil
            && (category == "Cuenta negocio" || category == "Negocio en Apartalo")
    }

    var kindLabel: String {
        if pending == true || !isLinkedAccount { return "En revisión" }
        return category == "Negocio en Apartalo" ? "Cuenta negocio" : category
    }
}

/// Una sede del negocio (Keyla, 20 Nov 2026: un negocio puede tener 2 o más).
/// spotId: el lugar de Buddy elegido en el mapa, o nil si es un punto nuevo.
struct BusinessLocation: Codable, Hashable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var lat: Double
    var lng: Double
    var spotId: String? = nil
    var address: String? = nil
    var isMain = false
    // Horario y contenido son de cada sede (Keyla, 20 Nov 2026).
    var hours: [DayHours]? = nil
    var photoFiles: [String]? = nil
    var videoFiles: [String]? = nil
    /// Sin local físico (Keyla, 22 Nov 2026): solo entrega; no va al mapa.
    var noPlace: Bool? = nil
}

struct BusinessLocationPickRoute: Hashable { let businessId: String }
/// Ficha de una sede: su horario y sus fotos/videos.
struct BusinessLocationRoute: Hashable {
    let businessId: String; let locationId: String
    /// Desde "Siguiente: Agrega el horario…": abre con el horario ya en edición (Keyla, 26 Nov 2026).
    var editHours: Bool = false
}

/// Agregar una sede (Keyla, 20 Nov 2026): primero se buscan los lugares de
/// Buddy cercanos, porque un buddy o un turista pudo crearlo antes; el negocio
/// lo reclama como suyo en vez de duplicarlo. Si no está, el mismo mapa de
/// "Compartir un lugar". Antes de guardar un punto nuevo se revisa otra vez si
/// hay un lugar a pocos metros.
struct BusinessLocationPicker: View {
    let businessId: String
    /// Modo paso de "Agrega tu negocio" (Keyla, 21 Nov 2026): devuelve el lugar
    /// elegido en vez de guardarlo en un negocio que aún no existe.
    var onPicked: ((BusinessLocation) -> Void)? = nil
    /// Nombre de la sede = nombre del negocio (sin campo extra).
    var knownName: String? = nil
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = AccountStore.shared
    private var businessName: String? {
        knownName ?? store.businesses.first(where: { $0.id == businessId })?.name
    }
    // Primero las opciones de "Añadir lugar"; el mapa es una de ellas.
    @State private var step: Step = .nearby
    @State private var nearby: [APINearbySpot] = []
    @State private var loadingNearby = true
    @State private var errorText: String?
    @State private var pendingNew: (name: String, lat: Double, lng: Double)?
    @State private var closeToNew: [APINearbySpot] = []
    @State private var mapPlaces: [MKMapItem] = []
    enum Step { case coverFirst, nearby, map, confirmNew, noPlace, cover }
    /// Mi negocio: primero la foto de portada, después la ubicación (Keyla, 26 Nov 2026).
    private var coverFirst: Bool { onPicked == nil }
    @State private var pendingCover: Data?
    @State private var finishing = false
    /// Una sola pantalla: portada + ubicación + Guardar (Keyla, 26 Nov 2026).
    enum PendingPick { case place(name: String, lat: Double, lng: Double, spotId: String?), noPlace }
    @State private var pendingPick: PendingPick?
    @State private var committing = false
    /// Dirección del punto nuevo (calle), para mostrar en "Ubicación elegida".
    @State private var pendingAddress: String?
    private var previewCard: APIPlaceCard {
        APIPlaceCard(id: "preview", name: pendingPlaceName ?? businessName ?? "", destinationId: nil, destinationName: nil,
                     lat: 0, lng: 0, distanceMeters: nil, coverUrl: nil, coverUrls: nil, coverPhotos: nil,
                     coverAuthorName: nil, coverAuthorAvatarUrl: nil, category: nil,
                     photoCount: 0, isNew: false, buddyCount: 0, buddies: [])
    }
    private var pendingPlaceName: String? {
        if case .place(let name, _, _, _) = pendingPick { return name }
        return nil
    }
    private var pendingPickLabel: String? {
        switch pendingPick {
        case .place(let name, _, _, let spotId): return spotId == nil ? (pendingAddress ?? "Punto en el mapa") : name
        case .noPlace: return "No tengo local físico"
        case nil: return nil
        }
    }

    private var start: (lat: Double, lng: Double)? {
        LocationService.current?.userLocation.map { ($0.coordinate.latitude, $0.coordinate.longitude) }
    }

    var body: some View {
        Group {
            switch step {
            case .coverFirst: coverFirstStep
            case .nearby: nearbyStep
            case .map: mapStep
            case .confirmNew: confirmNewStep
            case .noPlace: noPlaceStep
            case .cover: coverStep
            }
        }
        .modifier(PickerChrome(embedded: onPicked != nil, step: $step, hasList: !nearby.isEmpty || onPicked == nil,
                               coverFirst: coverFirst, dismiss: { dismiss() }))
        .task {
            await loadNearby()
            // Sin sugerencias de Buddy, una pantalla con un solo botón no sirve: directo al mapa.
            // En Mi negocio la lista también ofrece "No tengo local físico": no se salta.
            if nearby.isEmpty && step == .nearby && onPicked != nil { step = .map }
        }
    }

    // MARK: Paso 1: ¿tu negocio ya está en Buddy?

    @ViewBuilder private var nearbyStep: some View {
        if coverFirst { whereStep } else { nearbyList }
    }

    @State private var hereAddress: String?

    /// Paso 1 (tablero «Agregar ubicación · 1. ¿Dónde está?», 2 Dic 2026).
    private var whereStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                StepDots(current: 1, total: 3).frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 4) {
                    Text("PASO 1 DE 3 · UBICACIÓN").font(.system(size: 11, weight: .bold)).tracking(1.2)
                        .foregroundStyle(Color.terracota600)
                    Text("¿Dónde está \(businessName ?? "tu negocio")?").font(.system(size: 28, weight: .heavy)).tracking(-0.7)
                        .foregroundStyle(Color.verde900).fixedSize(horizontal: false, vertical: true)
                    Text("Los viajeros llegarán a este punto, así que marca la entrada.")
                        .font(.system(size: 14)).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                }
                Button { Haptic.medium(); useCurrentLocation() } label: {
                    whereOption(icon: "location.fill", filled: true, title: "Estoy en mi negocio ahora", badge: "MÁS PRECISO",
                                subtitle: hereAddress.map { "Usar mi ubicación: \($0)" } ?? "Usar mi ubicación", chevron: false)
                }
                .buttonStyle(.pressable)
                Button { focus = nil; focusSpotId = nil; withAnimation { step = .map } } label: {
                    whereOption(icon: "map", filled: false, title: "Buscar en el mapa", badge: nil,
                                subtitle: "Si no estás en tu negocio ahora", chevron: true)
                }
                .buttonStyle(.pressable)
                Button {
                    pendingPick = .noPlace
                    Task { await prefillCurrentCity() }
                    withAnimation { step = .coverFirst }
                } label: {
                    whereOption(icon: "shippingbox", filled: false, title: "No tengo local físico", badge: nil,
                                subtitle: "Vendo por delivery o en ferias. Aparecerás en las listas, no en el mapa.", chevron: true)
                }
                .buttonStyle(.pressable)
                if let errorText { Text(errorText).font(BT.footnote).foregroundStyle(Color.errorRed) }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 40)
        }
        .background(Color.lienzo)
        .task {
            guard hereAddress == nil, let c = start else { return }
            if let m = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.lat, longitude: c.lng)).first {
                let t = [m.thoroughfare, m.locality].compactMap { $0 }.joined(separator: ", ")
                if !t.isEmpty { hereAddress = t }
            }
        }
    }

    private func whereOption(icon: String, filled: Bool, title: String, badge: String?, subtitle: String, chevron: Bool) -> some View {
        HStack(spacing: 14) {
            Group {
                switch icon {
                case "location.fill": BuddyIcon(name: .miUbicacion, size: 24, color: filled ? .white : .verde900)
                case "map": BuddyIcon(name: .explorar, size: 24, color: filled ? .white : .verde900)
                case "shippingbox": BuddyIcon(name: .productos, size: 24, color: filled ? .white : .verde900, duotone: false)
                default: Image(systemName: icon).font(.system(size: 20, weight: .medium)).foregroundStyle(filled ? Color.white : Color.verde900)
                }
            }
                .frame(width: 48, height: 48)
                .background(filled ? Color.verde900 : Color.paleSage, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 16, weight: .bold)).foregroundStyle(Color.verde900)
                    if let badge {
                        Text(badge).font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                            .padding(.horizontal, 7).frame(height: 20)
                            .background(Color(red: 0xE8/255, green: 0x89/255, blue: 0x4E/255), in: Capsule())
                    }
                }
                Text(subtitle).font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if chevron { Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted) }
        }
        .padding(16)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.verde900, lineWidth: filled ? 2 : 0))
        .contentShape(Rectangle())
    }

    private var nearbyList: some View {
        // Misma experiencia que "Añadir lugar" (Lugares que recomiendas).
        ScrollView {
            VStack(spacing: Spacing.md) {
                VStack(alignment: .leading, spacing: 4) {
                    if coverFirst { Text("Paso 1 de 2").font(BT.caption1).foregroundStyle(Color.inkMuted) }
                    Text("¿DÓNDE ESTÁ TU NEGOCIO?")
                        .font(BT.eyebrow).tracking(2).foregroundStyle(Color.inkMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, Spacing.lg)
                ForEach(nearby.prefix(5)) { spot in
                    Button { Haptic.medium(); claim(spot) } label: {
                        PlaceOptionRow(icon: "mappin.circle.fill", title: spot.name,
                                       subtitle: spot.isPendingApproval ? "\(spot.distanceLabel) · por revisar" : spot.distanceLabel)
                    }
                    .buttonStyle(.pressable)
                }
                // Solo lugares registrados en Buddy (Keyla, 21 Nov 2026).
                Button { focus = nil; focusSpotId = nil; withAnimation { step = .map } } label: {
                    PlaceOptionRow(icon: "map", title: "Buscar en el mapa", subtitle: nil)
                }
                .buttonStyle(.pressable)
                // Sin local físico (Keyla, 22 Nov 2026): solo eligen dónde entregan.
                if onPicked == nil {
                    Button {
                        // Pantalla única: "sin local" va directo al paso 2 con ciudades + portada (Keyla, 26 Nov 2026).
                        if coverFirst {
                            pendingPick = .noPlace
                            Task { await prefillCurrentCity() }
                            withAnimation { step = .coverFirst }
                        } else { withAnimation { step = .noPlace } }
                    } label: {
                        PlaceOptionRow(icon: "shippingbox", title: "No tengo local físico", subtitle: nil)
                    }
                    .buttonStyle(.pressable)
                }
                if let errorText {
                    Text(errorText).font(BT.caption1).foregroundStyle(Color.errorRed)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, Spacing.edge)
        }
        .background(Color.canvas)
    }

    private func useCurrentLocation() {
        guard let c = start else {
            errorText = "Activa tu ubicación o busca en el mapa."
            LocationService.current?.requestPermission()
            return
        }
        guard let name = businessName, !name.isEmpty else { withAnimation { step = .map }; return }
        Task { await checkBeforeNew(name: name, lat: c.lat, lng: c.lng) }
    }

    private func spotRow(_ spot: APINearbySpot) -> some View {
        HStack(spacing: 12) {
            LocationPin(size: 16)
                .frame(width: 40, height: 40)
                .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(spot.name).font(BT.footnoteBold).foregroundStyle(Color.ink).lineLimit(2)
                Text(spot.isPendingApproval ? "\(spot.distanceLabel) · por revisar" : spot.distanceLabel)
                    .font(BT.caption1).foregroundStyle(Color.inkMuted)
            }
            Spacer(minLength: 4)
            Text("Es mío").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.brand)
                .padding(.horizontal, 10).padding(.vertical, 5).background(Color.sageTint, in: Capsule())
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func mapPlaceRow(_ item: MKMapItem) -> some View {
        let meters: Int? = {
            guard let s = start, let l = item.placemark.location else { return nil }
            return Int(CLLocation(latitude: s.lat, longitude: s.lng).distance(from: l))
        }()
        return HStack(spacing: 12) {
            LocationPin(size: 16)
                .frame(width: 40, height: 40)
                .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name ?? "").font(BT.footnoteBold).foregroundStyle(Color.ink).lineLimit(2)
                Text(meters.map { "a \($0) m" } ?? "Cerca").font(BT.caption1).foregroundStyle(Color.inkMuted)
            }
            Spacer(minLength: 4)
            Text("Es mío").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.brand)
                .padding(.horizontal, 10).padding(.vertical, 5).background(Color.sageTint, in: Capsule())
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    // Tocar un lugar de la lista no guarda nada: abre el mapa ahí (Keyla, 21 Nov 2026).
    @State private var focus: (lat: Double, lng: Double)?
    @State private var focusSpotId: String?

    private func claimMapPlace(_ item: MKMapItem) {
        let c = item.placemark.coordinate
        focus = (c.latitude, c.longitude); focusSpotId = nil
        withAnimation { step = .map }
    }

    // MARK: Paso 2: mapa (mismo que Compartir un lugar)

    private var mapStep: some View {
        ElegirLugarEnMapaView(
            initialCoords: start,
            categories: [],   // una sede no necesita categoría de lugar
            isSubmitting: false,
            errorMessage: errorText,
            onPickSpot: { spot in add(name: spot.name, lat: spot.lat, lng: spot.lng, spotId: spot.id) },
            onPropose: { name, _, lat, lng in Task { await checkBeforeNew(name: name, lat: lat, lng: lng) } },
            pickTitle: "Es mi negocio",
            proposeTitle: coverFirst ? "Confirmar este punto" : "Guardar ubicación",
            newEyebrow: "",
            namePlaceholder: "Nombre del lugar",
            suggestMapPlaces: true,
            fixedName: businessName,
            focus: focus,
            focusSpotId: focusSpotId,
            onSwipeBack: { if nearby.isEmpty && onPicked != nil { dismiss() } else { withAnimation { step = .nearby } } }
        )
    }

    // MARK: Sin local físico: dónde entrega

    @State private var noPlaceAreas: [CoverageDestination] = []
    @State private var savingNoPlace = false

    private var noPlaceStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.md) {
                VStack(alignment: .leading, spacing: 4) {
                    if coverFirst { Text("Paso 1 de 2").font(BT.caption1).foregroundStyle(Color.inkMuted) }
                    Text("¿EN QUÉ CIUDADES ATIENDES?")
                        .font(BT.eyebrow).tracking(2).foregroundStyle(Color.inkMuted)
                }
                .padding(.top, Spacing.lg)
                // Ya va la ciudad donde está; solo agrega otras si también atiende allí (Keyla, 26 Nov 2026).
                Text("Agrega otras si también atiendes allí.")
                    .font(BT.footnote).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
                DestinationChipsPicker(selection: $noPlaceAreas, fieldColor: .surface)
                if let errorText { Text(errorText).font(BT.caption1).foregroundStyle(Color.errorRed) }
                Button {
                    if coverFirst { pendingPick = .noPlace; withAnimation { step = .coverFirst } }
                    else { Task { await saveNoPlace() } }
                } label: {
                    HStack(spacing: 8) {
                        if savingNoPlace { ProgressView().tint(Color.inkInverse) }
                        Text(coverFirst ? "Siguiente" : "Guardar").font(BT.headline)
                    }
                    .foregroundStyle(Color.inkInverse)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(noPlaceAreas.isEmpty ? Color.inkMuted.opacity(0.4) : Color.ink, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(noPlaceAreas.isEmpty || savingNoPlace)
            }
            .padding(.horizontal, Spacing.edge)
        }
        .background(Color.canvas)
        .task { await prefillCurrentCity() }
    }

    /// La ciudad actual del dueño (misma resolución que Inicio), si aún no eligió ninguna.
    private func prefillCurrentCity() async {
        guard noPlaceAreas.isEmpty, let s = start,
              let r = try? await APIClient.shared.resolveLocation(lat: s.lat, lng: s.lng),
              noPlaceAreas.isEmpty else { return }
        noPlaceAreas = [CoverageDestination(id: r.destinationId, name: r.destinationName)]
    }

    private func saveNoPlace() async {
        guard let name = businessName, !name.isEmpty else { return }
        savingNoPlace = true
        defer { savingNoPlace = false }
        do {
            let spot = try await APIClient.shared.createAreaSpot(farmId: businessId, name: name,
                                                                 destinationIds: noPlaceAreas.map(\.id))
            guard var b = store.businesses.first(where: { $0.id == businessId }) else { return }
            var list = b.locations ?? []
            var loc = BusinessLocation(name: spot.name, lat: spot.lat, lng: spot.lng, spotId: spot.id)
            loc.noPlace = true
            loc.isMain = list.isEmpty
            list.append(loc)
            b.locations = list
            store.update(b)
            Haptic.success()
            // Sin foto no sale en Inicio: se pide la portada antes de cerrar.
            coverCtx = BusinessEditContext(businessId: businessId, locationId: loc.id, spotId: spot.id)
            if coverFirst { await uploadPendingCoverAndClose() } else { withAnimation { step = .cover } }
        } catch {
            errorText = "No pudimos guardar. Intenta de nuevo."
        }
    }

    // MARK: Último paso: la foto de portada (Keyla, 23 Nov 2026)
    // La misma tarjeta de Inicio del negocio, apagada con un "+", como la
    // tarjeta vacía de Ubicaciones. Al subirla se ve la portada real.

    @State private var coverCtx: BusinessEditContext?
    @State private var coverCapture = false
    @ObservedObject private var ownerPhotos = OwnerPhotoStore.shared

    /// Paso 1 en Mi negocio: la portada, guardada en memoria hasta elegir el lugar.
    @State private var coverFirstCapture = false
    @State private var galleryItem: PhotosPickerItem?
    private var coverFirstStep: some View {
        let img = pendingCover.flatMap { UIImage(data: $0) }
        return ScrollView {
            VStack(alignment: .leading, spacing: Spacing.md) {
                StepDots(current: 3, total: 3).frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 4) {
                    Text("PASO 3 DE 3 · PORTADA").font(.system(size: 11, weight: .bold)).tracking(1.2)
                        .foregroundStyle(Color.terracota600)
                    Text("Elige tu foto de portada").font(.system(size: 28, weight: .heavy)).tracking(-0.7)
                        .foregroundStyle(Color.verde900)
                    Text("Así te verán los viajeros en Inicio. Una foto de la entrada o del local funciona mejor.")
                        .font(.system(size: 14)).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                }
                Button { withAnimation { step = .nearby } } label: {
                    HStack(spacing: 12) {
                        LocationPin(size: 16)
                            .frame(width: 40, height: 40)
                            .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 10))
                        Text(pendingPickLabel ?? "Elegir ubicación")
                            .font(BT.footnoteBold)
                            .foregroundStyle(pendingPickLabel == nil ? Color.brand : Color.ink)
                            .lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Text(pendingPickLabel == nil ? "" : "Cambiar")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.brand)
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.brand)
                    }
                    .padding(12)
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.lg))
                }
                .buttonStyle(.plain)

                Text("Vista previa en Inicio").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.inkMuted)
                    .padding(.top, Spacing.sm)
                Button { coverFirstCapture = true } label: {
                    // La misma tarjeta (y medidas) de los lugares en Inicio (Keyla, 26 Nov 2026).
                    HomePlaceCard(card: previewCard, large: false, localImage: img)
                        .overlay {
                            if img == nil {
                                Image(systemName: "plus")
                                    .font(.system(size: 22, weight: .semibold)).foregroundStyle(Color.white)
                                    .frame(width: 52, height: 52).background(Color.brand, in: Circle())
                                    .offset(y: -22)
                            }
                        }
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(img == nil ? "Elegir foto de portada" : "Cambiar foto de portada")
                HStack(spacing: 10) {
                    Button { coverFirstCapture = true } label: {
                        Label { Text("Tomar foto") } icon: { BuddyIcon(name: .fotos, size: 20) }.font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                            .frame(maxWidth: .infinity).frame(height: 48).background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    PhotosPicker(selection: $galleryItem, matching: .images) {
                        Label { Text("Galería") } icon: { BuddyIcon(name: .fotos, size: 20) }.font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900)
                            .frame(maxWidth: .infinity).frame(height: 48).background(Color.white, in: Capsule())
                    }
                    .onChange(of: galleryItem) { _, item in
                        Task {
                            if let d = try? await item?.loadTransferable(type: Data.self),
                               let ui = UIImage(data: d), let jpg = ui.jpegData(compressionQuality: 0.85) { pendingCover = jpg }
                        }
                    }
                }

                if case .noPlace = pendingPick {
                    Text("¿EN QUÉ CIUDADES ATIENDES?")
                        .font(BT.eyebrow).tracking(2).foregroundStyle(Color.inkMuted)
                        .padding(.top, Spacing.sm)
                    Text("Agrega otras si también atiendes allí.")
                        .font(BT.footnote).foregroundStyle(Color.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    DestinationChipsPicker(selection: $noPlaceAreas, fieldColor: .surface)
                }
                if let errorText { Text(errorText).font(BT.caption1).foregroundStyle(Color.errorRed) }
                if let e = ownerPhotos.errorText { Text(e).font(BT.caption1).foregroundStyle(Color.errorRed) }

                let citiesOK: Bool = { if case .noPlace = pendingPick { return !noPlaceAreas.isEmpty }; return true }()
                let ready = img != nil && pendingPick != nil && citiesOK && !finishing
                if ready {
                    Label("Al guardar, \(businessName ?? "tu negocio") aparecerá en Inicio", systemImage: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 0x2F/255, green: 0x7A/255, blue: 0x4F/255))
                        .frame(maxWidth: .infinity)
                }
                Button { Task { await saveAll() } } label: {
                    HStack(spacing: 8) {
                        if finishing { ProgressView().tint(Color.inkInverse) }
                        Text("Guardar y publicar ubicación").font(BT.headline)
                    }
                    .foregroundStyle(Color.inkInverse)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(ready ? Color.ink : Color.inkMuted.opacity(0.4), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!ready)
                .padding(.top, Spacing.sm)
            }
            .padding(.horizontal, Spacing.edge)
        }
        .background(Color.canvas)
        .photoCapture(isPresented: $coverFirstCapture) { datas in
            if let jpg = datas.first { pendingCover = jpg }
        }
    }

    private func saveAll() async {
        guard let pick = pendingPick, pendingCover != nil else { return }
        finishing = true
        committing = true
        defer { committing = false }
        switch pick {
        case .place(let name, let lat, let lng, let spotId):
            // Punto nuevo: se crea su ficha (queda en revisión) para poder guardar la portada,
            // y el negocio la reclama antes de subir la foto (Keyla, 26 Nov 2026).
            var id = spotId
            do {
                if id == nil {
                    id = try await APIClient.shared.proposeSpot(name: name, lat: lat, lng: lng).id
                }
                if let id { try await APIClient.shared.claimFincasSpot(spotId: id, farmId: businessId) }
            } catch {
                errorText = id == nil
                    ? "No pudimos crear el lugar. Revisa tu conexión e intenta de nuevo."
                    : "No pudimos confirmar este lugar como tuyo. Si ya pertenece a otro negocio, escríbenos."
                finishing = false
                return
            }
            add(name: name, lat: lat, lng: lng, spotId: id)
        case .noPlace:
            await saveNoPlace()
        }
        // add() sube la portada y cierra; si algo falló, se queda aquí con el error.
        if errorText != nil { finishing = false }
    }

    private func uploadPendingCoverAndClose() async {
        guard let ctx = coverCtx, let jpg = pendingCover else { dismiss(); return }
        finishing = true
        await ownerPhotos.add(ctx, images: [jpg])
        finishing = false
        if ownerPhotos.errorText != nil {
            // Falló la subida: se queda en el paso de portada para reintentar.
            withAnimation { step = .cover }
        } else {
            dismiss()
        }
    }

    private var coverStep: some View {
        let ctx = coverCtx
        let cover = ctx.flatMap { ownerPhotos.cover($0.spotId) }
        let uploading = ctx.map { ownerPhotos.uploading.contains($0.spotId) } ?? false
        let card = APIPlaceCard(id: ctx?.spotId ?? "new", name: businessName ?? "", destinationId: nil, destinationName: nil,
                                lat: 0, lng: 0, distanceMeters: nil, coverUrl: cover, coverUrls: nil, coverPhotos: nil,
                                coverAuthorName: nil, coverAuthorAvatarUrl: nil, category: nil,
                                photoCount: cover == nil ? 0 : 1, isNew: false, buddyCount: 0, buddies: [])
        return ScrollView {
            VStack(alignment: .leading, spacing: Spacing.md) {
                Text("FOTO DE PORTADA")
                    .font(BT.eyebrow).tracking(2).foregroundStyle(Color.inkMuted)
                    .padding(.top, Spacing.lg)
                Button { coverCapture = true } label: {
                    HomePlaceCard(card: card, large: true)
                        .id(cover ?? "none")
                        .opacity(cover == nil ? 0.5 : 1)
                        .overlay {
                            if uploading {
                                ProgressView().tint(Color.white)
                                    .frame(width: 52, height: 52).background(Color.brand, in: Circle())
                                    .offset(y: -30)
                            } else if cover == nil {
                                Image(systemName: "plus")
                                    .font(.system(size: 22, weight: .semibold)).foregroundStyle(Color.white)
                                    .frame(width: 52, height: 52).background(Color.brand, in: Circle())
                                    .offset(y: -30)
                            }
                        }
                }
                .buttonStyle(.plain)
                .disabled(uploading || ctx == nil)
                .accessibilityLabel(cover == nil ? "Elegir foto de portada" : "Cambiar foto de portada")
                if let e = ownerPhotos.errorText { Text(e).font(BT.caption1).foregroundStyle(Color.errorRed) }
                Button { dismiss() } label: {
                    Text("Listo").font(BT.headline)
                        .foregroundStyle(Color.inkInverse)
                        .frame(maxWidth: .infinity).frame(height: 52)
                        .background(cover == nil ? Color.inkMuted.opacity(0.4) : Color.ink, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(cover == nil)
            }
            .padding(.horizontal, Spacing.edge)
        }
        .background(Color.canvas)
        .photoCapture(isPresented: $coverCapture) { datas in
            guard let jpg = datas.first, let ctx else { return }
            Task {
                let old = ownerPhotos.photos(ctx.spotId)
                await ownerPhotos.add(ctx, images: [jpg])
                // Cambiar la elegida: la nueva pasa a ser la portada.
                if !old.isEmpty, let new = ownerPhotos.photos(ctx.spotId).last { await ownerPhotos.makeCover(ctx, new) }
            }
        }
    }

    // MARK: Paso 3: hay un lugar a pocos metros del punto nuevo

    /// 2b (tablero «¿Ya está en Buddy?», 2 Dic 2026): solo si hay uno cerca.
    private var confirmNewStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("ANTES DE SEGUIR").font(.system(size: 11, weight: .bold)).tracking(1.2).foregroundStyle(Color.terracota600)
                    Text("¿Tu negocio ya está en Buddy?").font(.system(size: 26, weight: .heavy)).tracking(-0.6)
                        .foregroundStyle(Color.verde900).fixedSize(horizontal: false, vertical: true)
                    Text(closeToNew.count == 1
                         ? "Encontramos este negocio \(closeToNew[0].distanceLabel) del punto que elegiste. Así evitamos que aparezca dos veces."
                         : "Encontramos estos negocios cerca del punto que elegiste. Así evitamos que aparezcan dos veces.")
                        .font(.system(size: 14)).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(closeToNew.prefix(3)) { spot in
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            Image(systemName: "storefront").font(.system(size: 20)).foregroundStyle(Color.verde900)
                                .frame(width: 48, height: 48).background(Color.paleSage, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(spot.name).font(.system(size: 16, weight: .bold)).foregroundStyle(Color.verde900)
                                Text(spot.distanceLabel).font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                                Text("Agregado por la comunidad").font(.system(size: 12)).foregroundStyle(Color.inkMuted)
                            }
                        }
                        Button {
                            if let lat = spot.lat, let lng = spot.lng { add(name: spot.name, lat: lat, lng: lng, spotId: spot.id) }
                        } label: {
                            Text("Es mi negocio: pedir acceso").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                                .frame(maxWidth: .infinity).frame(height: 48).background(Color.verde900, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Text("Si es tuyo, te pediremos una prueba (por ejemplo, tu RUC o una foto del local) antes de darte acceso.")
                            .font(.system(size: 12)).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(16)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
                }
                Text("Solo te mostramos negocios cercanos. Plazas, miradores y otros lugares públicos no aparecen aquí.")
                    .font(.system(size: 12)).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                if let p = pendingNew {
                    Button { add(name: p.name, lat: p.lat, lng: p.lng, spotId: nil) } label: {
                        Text("No, \(p.name) es otro negocio")
                            .font(.system(size: 15, weight: .bold)).foregroundStyle(Color.verde900).lineLimit(1)
                            .frame(maxWidth: .infinity).frame(height: 48)
                            .overlay(Capsule().strokeBorder(Color.verde900, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 40)
        }
        .background(Color.lienzo)
    }

    // MARK: Datos

    /// Solo lo útil (Keyla, 21 Nov 2026): lugares con un nombre parecido al del
    /// negocio, y los que están a pocos pasos. Nada de talleres a 200 m.
    private func loadNearby() async {
        guard let c = start else { loadingNearby = false; return }
        let here = CLLocation(latitude: c.lat, longitude: c.lng)
        let center = here.coordinate
        let name = businessName ?? ""
        async let spotsTask = try? await APIClient.shared.fetchNearbySpots(lat: c.lat, lng: c.lng, radius: 300)
        async let poisTask = try? await MKLocalSearch(request: MKLocalPointsOfInterestRequest(center: center, radius: 60)).start().mapItems
        async let byNameTask: [MKMapItem]? = {
            guard !name.isEmpty else { return nil }
            let r = MKLocalSearch.Request()
            r.naturalLanguageQuery = name
            r.region = MKCoordinateRegion(center: center, latitudinalMeters: 15_000, longitudinalMeters: 15_000)
            return try? await MKLocalSearch(request: r).start().mapItems
        }()
        let (spots, pois, byName) = await (spotsTask, poisTask, byNameTask)
        let dist: (CLLocation?) -> Double = { here.distance(from: $0 ?? here) }
        nearby = (spots ?? []).filter { spot in
            if NameMatch.similar(spot.name, name) { return true }
            guard let lat = spot.lat, let lng = spot.lng else { return false }
            return dist(CLLocation(latitude: lat, longitude: lng)) <= 60
        }
            .sorted { NameMatch.similar($0.name, name) && !NameMatch.similar($1.name, name) }
        let taken = Set(nearby.map { $0.name.lowercased() })
        var seen = Set<String>()
        let similar = (byName ?? []).filter { NameMatch.similar($0.name ?? "", name) }
        mapPlaces = Array((similar + (pois ?? []).sorted { dist($0.placemark.location) < dist($1.placemark.location) })
            .filter { item in
                let n = (item.name ?? "").lowercased()
                return !n.isEmpty && !taken.contains(n) && seen.insert(n).inserted
            }
            .prefix(5))
        loadingNearby = false
    }

    private func checkBeforeNew(name: String, lat: Double, lng: Double) async {
        let close = (try? await APIClient.shared.fetchNearbySpots(lat: lat, lng: lng, radius: 60)) ?? []
        if close.isEmpty {
            add(name: name, lat: lat, lng: lng, spotId: nil)
        } else {
            pendingNew = (name, lat, lng)
            closeToNew = close
            withAnimation { step = .confirmNew }
        }
    }

    private func claim(_ spot: APINearbySpot) {
        guard let lat = spot.lat, let lng = spot.lng else {
            errorText = "Ese lugar no tiene coordenadas. Búscalo en el mapa."
            return
        }
        focus = (lat, lng); focusSpotId = spot.id
        withAnimation { step = .map }
    }

    private func add(name: String, lat: Double, lng: Double, spotId: String?) {
        // En la pantalla única: elegir solo guarda la elección; "Guardar" la confirma.
        if coverFirst && !committing {
            pendingPick = .place(name: name.trimmingCharacters(in: .whitespaces), lat: lat, lng: lng, spotId: spotId)
            errorText = nil
            pendingAddress = nil
            if spotId == nil {
                // Punto nuevo: mostrar la calle, no el nombre del negocio (Keyla, 26 Nov 2026).
                CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: lat, longitude: lng)) { marks, _ in
                    guard let m = marks?.first else { return }
                    let text = [m.thoroughfare.map { t in m.subThoroughfare.map { "\(t) \($0)" } ?? t }, m.locality]
                        .compactMap { $0 }.joined(separator: ", ")
                    DispatchQueue.main.async { if !text.isEmpty { pendingAddress = text } }
                }
            }
            withAnimation { step = .coverFirst }
            return
        }
        if let onPicked {
            Haptic.success()
            onPicked(BusinessLocation(name: name.trimmingCharacters(in: .whitespaces), lat: lat, lng: lng, spotId: spotId, isMain: true))
            return
        }
        guard var b = store.businesses.first(where: { $0.id == businessId }) else { return }
        var list = b.locations ?? []
        if list.contains(where: { (spotId != nil && $0.spotId == spotId) || (abs($0.lat - lat) < 0.00005 && abs($0.lng - lng) < 0.00005) }) {
            errorText = "Esta ubicación ya está en tu lista."
            return
        }
        var loc = BusinessLocation(name: name.trimmingCharacters(in: .whitespaces), lat: lat, lng: lng, spotId: spotId)
        loc.isMain = list.isEmpty
        list.append(loc)
        b.locations = list
        store.update(b)
        Haptic.success()
        let id = loc.id
        CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: lat, longitude: lng)) { marks, _ in
            guard let m = marks?.first else { return }
            let text = [m.thoroughfare.map { t in m.subThoroughfare.map { "\(t) \($0)" } ?? t }, m.locality]
                .compactMap { $0 }.joined(separator: ", ")
            guard !text.isEmpty else { return }
            DispatchQueue.main.async {
                guard var bb = store.businesses.first(where: { $0.id == businessId }),
                      let k = bb.locations?.firstIndex(where: { $0.id == id }) else { return }
                bb.locations?[k].address = text
                store.update(bb)
            }
        }
        // La portada elegida al inicio se sube al lugar (Keyla, 26 Nov 2026).
        if let spotId {
            coverCtx = BusinessEditContext(businessId: businessId, locationId: id, spotId: spotId)
            if coverFirst { Task { await uploadPendingCoverAndClose() } } else { withAnimation { step = .cover } }
        } else {
            dismiss()
        }
    }
}

/// Barra del selector: sola (Agregar ubicación) o dentro de "Agrega tu negocio",
/// donde el flujo pone su propio encabezado y solo hace falta volver al paso 1.
private struct PickerChrome: ViewModifier {
    let embedded: Bool
    @Binding var step: BusinessLocationPicker.Step
    var hasList = true
    var coverFirst = false
    let dismiss: () -> Void
    private var atStart: Bool {
        step == .cover || step == .nearby || (step == .map && !hasList)
    }
    private func back() {
        if atStart { dismiss() }
        else if step == .coverFirst { withAnimation { step = .nearby } }
        else { withAnimation { step = step == .confirmNew ? .map : .nearby } }
    }
    func body(content: Content) -> some View {
        if embedded {
            content.safeAreaInset(edge: .top) {
                if !atStart {
                    HStack {
                        CircleBackButton { back() }
                        Spacer()
                    }
                    .padding(.horizontal, Spacing.edge).padding(.vertical, 6)
                }
            }
        } else {
            content
                .navigationTitle("Agregar ubicación")
                .navigationBarTitleDisplayMode(.inline)
                // Barra sólida como en Compartir un lugar: el mapa empieza debajo.
                .toolbarBackground(Color.surface, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        ToolbarBackButton { back() }
                    }
                }
        }
    }
}

/// Horario de un día: abierto/cerrado y horas en minutos desde las 00:00.
struct DayHours: Codable, Hashable, Identifiable {
    var day: Int            // 0 = lunes … 6 = domingo
    var open: Bool
    var from: Int           // minutos
    var to: Int
    var id: Int { day }
    static let names = ["Lunes", "Martes", "Miércoles", "Jueves", "Viernes", "Sábado", "Domingo"]
    static func defaults() -> [DayHours] {
        (0..<7).map { DayHours(day: $0, open: $0 < 6, from: 8 * 60, to: 18 * 60) }
    }
}
