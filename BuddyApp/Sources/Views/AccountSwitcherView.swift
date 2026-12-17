import SwiftUI
import PhotosUI
import AuthenticationServices
import CoreLocation
import MapKit

final class AccountStore: ObservableObject {
    static let shared = AccountStore()
    @Published var businesses: [ProtoBusiness] = [] { didSet { save() } }
    @Published var activeBusinessId: String? = nil { didSet { save() } }

    var active: ProtoBusiness? { businesses.first { $0.id == activeBusinessId } }

    private let key = "proto.business.accounts"
    private init() {
        if let d = UserDefaults.standard.data(forKey: key),
           let s = try? JSONDecoder().decode(Saved.self, from: d) {
            businesses = s.businesses; activeBusinessId = s.active
        }
    }
    private struct Saved: Codable { var businesses: [ProtoBusiness]; var active: String? }
    private func save() {
        let s = Saved(businesses: businesses, active: activeBusinessId)
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: key) }
    }
    /// Negocios que la persona quitó: la sincronización no los vuelve a agregar.
    private let removedKey = "proto.business.removed"
    private var removedIds: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: removedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: removedKey) }
    }

    /// Quita el negocio de esta cuenta (Keyla, 4 Dic 2026): borra el vínculo en
    /// el servidor y lo saca del teléfono. El negocio sigue en fincas.
    @MainActor
    func removeBusiness(id: String) async throws {
        guard let b = businesses.first(where: { $0.id == id }) else { return }
        if b.pending != true && !id.hasPrefix("pending-") {
            try await APIClient.shared.unlinkFincasBusiness(farmId: id)
            removedIds.insert(id)
        }
        businesses.removeAll { $0.id == id }
        if activeBusinessId == id { activeBusinessId = nil }
    }

    // MARK: Volver a agregar un negocio quitado (Keyla, 4 Dic 2026)
    // buddy-core ya no vuelve a vincular solo un negocio quitado: hay que pedirlo con
    // restoreFarmIds. Solo se pide cuando la persona lo agrega a propósito («Vincular»
    // en Crear o vincular negocio, o el enlace de invitación), nunca al sincronizar.

    /// Los de `farmIds` que la persona había quitado, sin repetir.
    static func removedAmong(_ farmIds: [String], removed: Set<String>) -> [String] {
        var seen = Set<String>()
        return farmIds.filter { removed.contains($0) && seen.insert($0).inserted }
    }

    /// Los negocios llamados `name` (sin mayúsculas ni tildes) que la persona había quitado.
    static func removedNamed(_ name: String, in list: [FincasAuth.Business], removed: Set<String>) -> [String] {
        let same = list.filter { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        return removedAmong(same.compactMap(\.farmId), removed: removed)
    }

    func removedAmong(_ farmIds: [String]) -> [String] { Self.removedAmong(farmIds, removed: removedIds) }

    /// Ya volvieron a vincularse en el servidor: dejan de estar quitados en el teléfono.
    func forgetRemoved(_ farmIds: [String]) {
        guard !farmIds.isEmpty else { return }
        removedIds.subtract(farmIds)
    }

    /// Unirse con el enlace de invitación es pedir el negocio a propósito: si la persona lo
    /// había quitado, vuelve a vincularse y deja de estar quitado. Sin señal no cambia nada.
    @MainActor
    func restoreRemoved(named name: String) async {
        let removed = removedIds
        guard !removed.isEmpty,
              let token = try? await FincasAuth.validIdToken(),
              let answer = try? await FincasAuth.session(idToken: token) else { return }
        let ids = Self.removedNamed(name, in: answer.businesses ?? [], removed: removed)
        guard !ids.isEmpty else { return }
        do {
            _ = try await APIClient.shared.linkFincasBusinesses(firebaseToken: token, restoreFarmIds: ids)
            forgetRemoved(ids)
        } catch {
            dlog("🏪 [Accounts] no se pudo volver a vincular \(name): \(error)")
        }
    }

    func update(_ b: ProtoBusiness) {
        if let i = businesses.firstIndex(where: { $0.id == b.id }) { businesses[i] = b }
    }

    /// Trae del servidor los negocios aprobados de esta persona que aún no están
    /// en el teléfono (Keyla, 21 Nov 2026: "El encanto" aprobado no aparecía,
    /// porque la lista solo crecía al vincular o al aprobarse uno pedido aquí).
    /// Si había uno "en revisión" con el mismo nombre, se reemplaza por el aprobado.
    @MainActor
    func syncFromServer() async {
        guard let token = try? await FincasAuth.validIdToken(),
              let answer = try? await FincasAuth.session(idToken: token) else { return }
        let approved = (answer.businesses ?? []).filter { $0.farmId != nil }
        // Reintento: negocios ya aprobados con ubicaciones que aún solo están en el teléfono.
        for b in businesses where b.pending != true && !b.id.hasPrefix("pending-")
            && (b.locations ?? []).contains(where: { $0.spotId == nil && ($0.lat != 0 || $0.lng != 0) }) {
            await pushLocalLocations(businessId: b.id)
        }
        let removed = removedIds
        let missing = approved.filter { a in !businesses.contains { $0.id == a.farmId } && !removed.contains(a.farmId ?? "") }
        guard !missing.isEmpty else { return }
        _ = try? await APIClient.shared.linkFincasBusinesses(firebaseToken: token)
        for a in missing {
            guard let farmId = a.farmId else { continue }
            if let i = businesses.firstIndex(where: {
                $0.pending == true && $0.name.compare(a.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) {
                let oldId = businesses[i].id, reviewCategory = businesses[i].category
                var b = businesses[i]; b.id = farmId; b.pending = nil; b.category = "Cuenta negocio"
                if activeBusinessId == oldId { activeBusinessId = farmId }
                businesses[i] = b
                await BusinessHomeView.handOffApproved(oldId: oldId, farmId: farmId, category: reviewCategory)
            } else {
                businesses.append(ProtoBusiness(id: farmId, name: a.name, category: "Cuenta negocio", contact: ""))
            }
            dlog("🏪 [Accounts] negocio aprobado agregado: \(a.name)")
        }
    }

    /// Ubicaciones guardadas en el teléfono mientras el negocio estaba «En revisión»
    /// (sin lugar en el servidor): al aprobarse se crean y se reclaman, como en el
    /// selector de ubicación (Keyla, 4 Dic 2026). Las que fallan quedan para el próximo intento.
    @MainActor
    func pushLocalLocations(businessId: String) async {
        guard let i = businesses.firstIndex(where: { $0.id == businessId }) else { return }
        var locs = businesses[i].locations ?? []
        var changed = false
        for (k, loc) in locs.enumerated() where loc.spotId == nil && (loc.lat != 0 || loc.lng != 0) {
            do {
                let id = try await APIClient.shared.proposeSpot(name: loc.name, lat: loc.lat, lng: loc.lng).id
                try await APIClient.shared.claimFincasSpot(spotId: id, farmId: businessId)
                // La referencia («Puerta verde») también sube: sin ella «Cómo llegar» queda sin detalle (Keyla, 4 Dic 2026).
                if let r = loc.reference?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
                    try? await APIClient.shared.saveSpotPlace(spotId: id, farmId: businessId, reference: r)
                }
                locs[k].spotId = id
                changed = true
            } catch {
                dlog("🏪 [Accounts] no se pudo subir la ubicación \(loc.name): \(error)")
            }
        }
        guard changed, let j = businesses.firstIndex(where: { $0.id == businessId }) else { return }
        businesses[j].locations = locs
    }
}

struct AccountsRoute: Hashable {}
struct RegisterBusinessRoute: Hashable {}

/// Yo · Cambiar de cuenta (tablero, 1 Dic 2026). A pantalla completa y no
/// como hoja desde abajo (regla 1 de diseño; Keyla, 2 Dic 2026): filas como
/// el tablero, la cuenta actual con check y «Crear o vincular negocio».
struct AccountSwitcherView: View {
    let personName: String
    let personAvatar: String?
    var onDone: () -> Void
    @ObservedObject private var store = AccountStore.shared
    @Environment(\.dismiss) private var dismiss
    /// Mensajes sin leer por negocio, junto a su nombre (Keyla, 4 Dic 2026).
    @State private var unread: [String: Int] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 12) {
                    CircleBackButton { dismiss() }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("TUS CUENTAS").font(.system(size: 11, weight: .bold)).tracking(1.2)
                            .foregroundStyle(Color.terracota600)
                        Text("Cambiar de cuenta").font(.system(size: 26, weight: .heavy)).tracking(-0.5)
                            .foregroundStyle(Color.verde900)
                            .accessibilityAddTraits(.isHeader)
                    }
                }

                VStack(spacing: 0) {
                    row(title: personName, subtitle: "Perfil personal", selected: store.activeBusinessId == nil, unread: unread["__me"] ?? 0) {
                        avatar
                    } action: {
                        store.activeBusinessId = nil; onDone()
                    }
                    ForEach(store.businesses) { b in
                        Rectangle().fill(Color.lineaSuave).frame(height: 1)
                        row(title: b.name, subtitle: subtitle(for: b), selected: store.activeBusinessId == b.id, unread: unread[b.id] ?? 0) {
                            AccountBusinessAvatar(business: b)
                        } action: {
                            store.activeBusinessId = b.id; onDone()
                        }
                        .opacity(b.pending == true ? 0.6 : 1)
                    }
                }
                .background(Color.white, in: RoundedRectangle(cornerRadius: 20))

                // Primero pide la cuenta y busca los negocios que ya tiene; crear uno nuevo
                // sale de ahí. Ir directo al formulario invitaba a crearlo dos veces (Keyla, 17 Dic 2026).
                NavigationLink(value: LinkBusinessRoute()) {
                    HStack(spacing: 12) {
                        Image(systemName: "plus").font(.system(size: 20, weight: .semibold)).foregroundStyle(Color.verde900)
                            .frame(width: 48, height: 48).background(Color.paleSage, in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Crear o vincular negocio").font(.system(size: 16, weight: .bold)).foregroundStyle(Color.verde900)
                            Text("Crea el perfil de tu negocio o únete a uno que ya está en Buddy")
                                .font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 140)
        }
        .background(Color.lienzo.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await store.syncFromServer()
            await loadUnread()
        }
    }

    private var avatar: some View {
        Circle().fill(Color.paleSage).frame(width: 48, height: 48)
            .overlay {
                CachedImage(urlString: personAvatar) { img in
                    img.resizable().scaledToFill().frame(width: 48, height: 48).clipShape(Circle())
                } placeholder: {
                    Image(systemName: "person").font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.brand)
                }
            }
    }

    /// Solo una categoría real del catálogo; nunca "Cuenta negocio" ni el nombre del socio.
    private func subtitle(for b: ProtoBusiness) -> String {
        if b.pending == true { return "Negocio · En revisión" }
        let category = b.isLinkedAccount || b.category == "Cuenta negocio" ? nil : b.category
        return ["Negocio", category].compactMap { $0 }.joined(separator: " · ")
    }

    /// Cuenta los mensajes sin leer de cada negocio (y del perfil personal) en paralelo.
    private func loadUnread() async { unread = await Self.unreadCounts() }

    /// Sin leer por cuenta ("__me" = perfil personal). También lo usa Ajustes (Keyla, 6 Dic 2026).
    @MainActor static func unreadCounts() async -> [String: Int] {
        let ids = AccountStore.shared.businesses.filter { $0.pending != true && !$0.id.hasPrefix("pending-") }.map(\.id)
        let counts = await withTaskGroup(of: (String, Int).self) { group in
            group.addTask { ("__me", (try? await APIClient.shared.businessConversations(farmId: nil))?.reduce(0) { $0 + ($1.unread ?? 0) } ?? 0) }
            for id in ids {
                group.addTask { (id, (try? await APIClient.shared.businessConversations(farmId: id))?.reduce(0) { $0 + ($1.unread ?? 0) } ?? 0) }
            }
            var r: [String: Int] = [:]
            for await (k, v) in group { r[k] = v }
            return r
        }
        return counts
    }

    private func row<Icon: View>(title: String, subtitle: String, selected: Bool, unread: Int = 0,
                                 @ViewBuilder icon: () -> Icon, action: @escaping () -> Void) -> some View {
        Button { Haptic.select(); action() } label: {
            HStack(spacing: 12) {
                icon()
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16, weight: .bold)).foregroundStyle(Color.verde900).lineLimit(1)
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(Color.inkMuted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if unread > 0 {
                    Text(unread > 99 ? "99+" : "\(unread)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 7).frame(minWidth: 22, minHeight: 22)
                        .background(Color.terracota600, in: Capsule())
                        .accessibilityLabel("\(unread) mensajes sin leer")
                }
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(.white)
                        .frame(width: 26, height: 26).background(Color.verde900, in: Circle())
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}


/// Foto del negocio en Cambiar de cuenta: la misma portada que el encabezado del
/// panel (foto del dueño o la primera del lugar); sin foto, el ícono. Sin aro
/// (Keyla, 2 Dic 2026: ninguna foto de perfil lleva aro).
private struct AccountBusinessAvatar: View {
    let business: ProtoBusiness
    @ObservedObject private var ownerPhotos = OwnerPhotoStore.shared
    @State private var feedCover: String?

    private var spotId: String? {
        let locs = business.locations ?? []
        return (locs.first(where: \.isMain) ?? locs.first)?.spotId
    }
    private var cover: String? { spotId.flatMap { ownerPhotos.cover($0) } ?? feedCover }

    var body: some View {
        Group {
            if let cover {
                CachedImage(urlString: cover) { img in img.resizable().scaledToFill() } placeholder: { icon }
            } else { icon }
        }
        .frame(width: 48, height: 48)
        .clipShape(Circle())
        .task(id: spotId) {
            guard let spotId else { return }
            await ownerPhotos.load(spotId)
            if ownerPhotos.cover(spotId) == nil,
               let g = try? await APIClient.shared.fetchSpotGallery(spotId: spotId, limit: 1) {
                feedCover = g.visits.first?.coverPhoto
            }
        }
    }

    private var icon: some View {
        Image(systemName: "storefront")
            .font(.system(size: 18, weight: .medium)).foregroundStyle(Color.verde900)
            .frame(width: 48, height: 48)
            .background(Color.white, in: Circle())
    }
}


/// Mensajes sin leer en las OTRAS cuentas (no la activa): círculo rojo en «Yo/Negocio»,
/// en «Tu perfil ⌄» / «Tu negocio ⌄» y en Ajustes › Cambiar de cuenta (Keyla, 6 Dic 2026).
@MainActor final class OtherAccountsUnread: ObservableObject {
    static let shared = OtherAccountsUnread()
    @Published private(set) var count = 0
    func refresh() async {
        // Sin otras cuentas no hay nada que contar (ni llamadas a la red).
        guard !AccountStore.shared.businesses.isEmpty else { count = 0; return }
        let counts = await AccountSwitcherView.unreadCounts()
        let active = AccountStore.shared.activeBusinessId ?? "__me"
        count = counts.filter { $0.key != active }.values.reduce(0, +)
    }
}
