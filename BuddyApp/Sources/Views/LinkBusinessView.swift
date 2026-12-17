import SwiftUI
import PhotosUI
import AuthenticationServices
import CoreLocation
import MapKit

// MARK: – Crear o vincular negocio (real, con fincas) — ADR-001
// Paso 1: la persona entra con la MISMA cuenta de Apple/Google que usa en
// Apartalo (Firebase apartalo-10146). Paso 2: Buddy pregunta a fincas qué
// negocios tiene. Paso 3: "Vincular" lo guarda en buddy-core (que vuelve a
// comprobarlo con fincas). Crear un negocio nuevo sigue en el prototipo local.

struct LinkBusinessRoute: Hashable {}

struct LinkBusinessView: View {
    var onDone: () -> Void
    @State private var phase: Phase = .start
    @State private var session: FincasAuth.Session? = nil
    @State private var answer: FincasAuth.SessionAnswer? = nil
    @State private var linking = false
    @State private var errorText: String? = nil

    enum Phase { case start, checking, result }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                Text("Crear o vincular negocio")
                    .font(.system(.largeTitle).weight(.bold))
                    .foregroundStyle(Color.brand)
                switch phase {
                case .start: startCard
                case .checking:
                    HStack(spacing: 10) {
                        ProgressView().tint(Color.brand)
                        Text("Buscando tus negocios…").font(BT.callout).foregroundStyle(Color.inkMuted)
                    }
                    .padding(.top, Spacing.md)
                case .result: resultView
                }
                if let errorText {
                    Text(errorText).font(BT.footnote).foregroundStyle(Color.errorRed)
                }
            }
            .padding(.horizontal, Spacing.edge)
            .padding(.top, Spacing.md)
            .padding(.bottom, 100)
        }
        .background(Color.canvas)
        .task { await resumeSavedSession() }
    }

    private var startCard: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Text("Entra con la cuenta de Apple o Google de tu negocio. Así vemos si ya lo tienes y no se crea dos veces.")
                .font(BT.callout).foregroundStyle(Color.ink)
                .fixedSize(horizontal: false, vertical: true)
            providerButton("Continuar con Apple", icon: "apple.logo", provider: .apple)
            providerButton("Continuar con Google", icon: "g.circle", provider: .google)
        }
    }

    private func providerButton(_ title: String, icon: String, provider: IdentityCredential.Provider) -> some View {
        Button {
            Task { await check(provider) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                Text(title).font(BT.footnoteBold)
            }
            .frame(maxWidth: .infinity).frame(height: 52)
            .background(Color.brand, in: Capsule())
            .foregroundStyle(Color.inkInverse)
        }
        .buttonStyle(.pressable)
    }

    @ViewBuilder private var resultView: some View {
        let list = (answer?.businesses ?? []).filter { $0.farmId != nil }
        if answer?.status == "business_pending" {
            infoCard(icon: "clock", title: "Tu negocio está en revisión",
                     text: "\(answer?.businessName ?? "Tu negocio") está en revisión. Entra a Cambiar de cuenta para ver si ya está aprobado.")
        } else if !list.isEmpty {
            // Texto propio: SectionTitle pasa todo a minúscula y "Apartalo" es un nombre.
            HStack(spacing: 8) {
                Text("Tus negocios")
                    .font(.system(.title3).weight(.bold))
                    .foregroundStyle(Color.brand)
                Text("\(list.count)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.brand)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Color.paleSage, in: Capsule())
            }
            VStack(spacing: Spacing.sm) {
                ForEach(list) { b in
                    HStack(spacing: 12) {
                        Image(systemName: "storefront")
                            .font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.brand)
                            .frame(width: 44, height: 44)
                            .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(b.name).font(BT.headline).foregroundStyle(Color.ink)
                            Text((AccountStore.shared.businesses.contains { $0.id == b.farmId } ? "Ya vinculado · " : "")
                                 + (b.role == "owner" ? "Dueña o dueño" : "Equipo"))
                                .font(BT.footnote).foregroundStyle(Color.inkMuted)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(Color.surface)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
                    .cardShadow()
                }
            }
            // Si todos ya están vinculados no hace falta el botón.
            if !list.allSatisfy({ b in AccountStore.shared.businesses.contains { $0.id == b.farmId } }) {
            Button { Task { await link() } } label: {
                HStack(spacing: 8) {
                    if linking { ProgressView().tint(Color.inkInverse) }
                    Text(list.count == 1 ? "Vincular este negocio" : "Vincular estos negocios").font(BT.footnoteBold)
                }
                .frame(maxWidth: .infinity).frame(height: 52)
                .background(Color.brand, in: Capsule())
                .foregroundStyle(Color.inkInverse)
            }
            .disabled(linking)
            }
            NavigationLink(value: RegisterBusinessRoute()) {
                Text("Crear otro negocio").font(BT.footnoteBold).foregroundStyle(Color.brand)
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .background(Color.sageTint, in: Capsule())
            }
        } else {
            infoCard(icon: "magnifyingglass", title: "No encontramos negocios con esta cuenta",
                     text: "¿Usaste otra cuenta? Puedes intentar con otra, o crear tu negocio.")
            Button { phase = .start; errorText = nil } label: {
                Text("Probar con otra cuenta").font(BT.footnoteBold).foregroundStyle(Color.brand)
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .background(Color.sageTint, in: Capsule())
            }
            NavigationLink(value: RegisterBusinessRoute()) {
                Text("Crear negocio").font(BT.footnoteBold).foregroundStyle(Color.inkInverse)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(Color.brand, in: Capsule())
            }
        }
    }

    private func infoCard(icon: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.brand)
                .frame(width: 40, height: 40)
                .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(BT.headline).foregroundStyle(Color.ink)
                Text(text).font(BT.footnote).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
        .cardShadow()
    }

    /// Sesión de Apartalo ya guardada (se vinculó antes): no se pide entrar
    /// otra vez, se buscan los negocios directo (Keyla, 20 Nov 2026).
    private func resumeSavedSession() async {
        guard phase == .start, FincasAuth.hasSavedSession else { return }
        phase = .checking
        do {
            let token = try await FincasAuth.validIdToken()
            session = FincasAuth.Session(idToken: token, refreshToken: "", uid: "")
            answer = try await FincasAuth.session(idToken: token)
            phase = .result
        } catch {
            dlog("🏪 [LinkBusiness] sesión guardada no sirvió: \(error)")
            phase = .start   // se pide entrar como siempre
        }
    }

    private func check(_ provider: IdentityCredential.Provider) async {
        errorText = nil
        do {
            let s = try await FincasAuth.signIn(with: provider)
            session = s
            FincasAuth.save(s)
            phase = .checking
            answer = try await FincasAuth.session(idToken: s.idToken)
            phase = .result
        } catch let e as ASAuthorizationError where e.code == .canceled {
            phase = .start   // la persona cerró la ventana: sin mensaje
        } catch let e as ASAuthorizationError {
            phase = .start
            dlog("🏪 [LinkBusiness] Apple error \(e.code.rawValue)")
            errorText = "Apple no pudo iniciar sesión en este dispositivo. Prueba con Google, o revisa que haya una cuenta de Apple en Ajustes."
        } catch {
            phase = .start
            errorText = error.localizedDescription
        }
    }

    private func link() async {
        guard let s = session else { return }
        linking = true
        defer { linking = false }
        do {
            // «Vincular» es agregarlos a propósito: los que la persona había quitado vuelven.
            let store = AccountStore.shared
            let restore = store.removedAmong((answer?.businesses ?? []).compactMap(\.farmId))
            let r = try await APIClient.shared.linkFincasBusinesses(firebaseToken: s.idToken, restoreFarmIds: restore)
            store.forgetRemoved(restore)
            let links = r.links ?? []
            for l in links where !store.businesses.contains(where: { $0.id == l.farmId }) {
                store.businesses.append(ProtoBusiness(id: l.farmId, name: l.name, category: "Cuenta negocio", contact: ""))
            }
            if let first = links.first { store.activeBusinessId = first.farmId }
            Haptic.success()
            onDone()
        } catch {
            errorText = "No pudimos guardar el vínculo en Buddy. Puede que la integración aún no esté activada en el servidor."
            dlog("🏪 [LinkBusiness] link falló: \(error)")
        }
    }
}
