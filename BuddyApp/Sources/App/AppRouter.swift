import SwiftUI

// MARK: – AppRouter
// Single source of truth for cross-tab navigation.
// Used as @EnvironmentObject in SwiftUI views, and via .shared from
// non-SwiftUI callers (NotificationRouter, AppDelegate).

final class AppRouter: ObservableObject {
    static let shared = AppRouter()

    @Published var selectedTab: AppTab = .inicio
    /// Pantallas abiertas encima de cada pestaña. Con una abierta no se desliza entre
    /// pestañas: el gesto es para volver atrás o para el mapa (Keyla, 29 Nov 2026).
    @Published var tabDepth: [AppTab: Int] = [:]
    /// Pantallas que esconden la barra de pestañas (p. ej. Comunidad · Publicación).
    @Published var hideTabBar = 0

    /// "Mis trips" vive en Yo (19 Nov 2026): abre Yo y empuja Mis trips.
    @Published var pendingMyTrips = false
    func openMyTrips() {
        pendingMyTrips = true
        switchTo(.yo)
    }

    /// Conversación con un negocio abierta desde una notificación.
    @Published var pendingBizChat: BusinessChatTarget? = nil

    /// Abre la conversación de la notificación. Si es una pregunta a uno de mis
    /// negocios, activa ese negocio primero para responder como él.
    func openBusinessChat(conversationId: String, farmId: String?) {
        Task { @MainActor in
            if let farmId, AccountStore.shared.businesses.contains(where: { $0.id == farmId }) {
                AccountStore.shared.activeBusinessId = farmId
            }
            switchTo(.conexiones)
            let biz = farmId == nil ? nil : AccountStore.shared.active
            let list = (try? await APIClient.shared.businessConversations(farmId: biz?.id)) ?? []
            let c = list.first { $0.id == conversationId }
            let title = (biz == nil ? c?.businessName : c?.travelerName) ?? (biz == nil ? "Negocio" : "Visitante")
            pendingBizChat = BusinessChatTarget(conversationId: conversationId, title: title)
        }
    }

    func switchTo(_ tab: AppTab) {
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.72)) {
                self.selectedTab = tab
            }
        }
    }

    func openPlace(lat: Double, lng: Double, name: String) {
        PlaceDeepLink.shared.pending = .init(lat: lat, lng: lng, name: name)
        switchTo(.inicio)
    }

    func openBuddyProfile() {
        switchTo(.yo)
    }
}

// MARK: – Esconder la barra de pestañas
// Una sola forma de esconder la barra flotante en pantallas de detalle (antes cada
// pantalla repetía su par onAppear/onDisappear). Cuenta una sola vez por pantalla,
// aunque onAppear llegue dos veces, y devuelve su parte al irse.
private struct HidesBuddyTabBar: ViewModifier {
    @State private var counted = false
    func body(content: Content) -> some View {
        content
            .onAppear {
                guard !counted else { return }
                counted = true
                AppRouter.shared.hideTabBar += 1
            }
            .onDisappear {
                guard counted else { return }
                counted = false
                AppRouter.shared.hideTabBar = max(0, AppRouter.shared.hideTabBar - 1)
            }
    }
}

extension View {
    /// Esconde la barra de pestañas mientras esta pantalla está abierta.
    func hidesBuddyTabBar() -> some View { modifier(HidesBuddyTabBar()) }
}

// MARK: – «Listo» sobre el teclado
// El teclado numérico (precio, tamaño, stock) no trae tecla para cerrarse.
extension View {
    /// Pone «Listo» encima del teclado para cerrarlo.
    func keyboardDoneBar() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Listo") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
                .fontWeight(.semibold)
            }
        }
    }
}
