import SwiftUI
import UIKit

// MARK: – Cuánto tiempo pasa la gente en cada pantalla (Keyla, 17 Dic 2026)
//
// Para decidir qué funciones sirven y cuáles no. Solo anota QUÉ pantalla, cuánto
// tiempo, cuántos toques y cómo salió: nunca qué tocó ni qué escribió.
// El tiempo con la app en segundo plano no cuenta.
@MainActor final class ScreenTime {
    typealias Screen = TelemetryEvent.Screen
    static let shared = ScreenTime(now: { Date() }, emit: { Telemetry.track($0) })

    private let now: () -> Date
    private let emit: (TelemetryEvent) -> Void
    init(now: @escaping () -> Date, emit: @escaping (TelemetryEvent) -> Void) { self.now = now; self.emit = emit }

    private struct Layer { let id: UUID; let screen: Screen; let tab: Int }
    /// Pantallas abiertas encima de las pestañas. Las pestañas siguen vivas aunque no
    /// se vean, por eso la principal se conoce por la pestaña elegida y no por onAppear.
    private var layers: [Layer] = []
    private var tab = 0
    private var tabScreen: Screen = .inicio
    private var current: Screen?
    private var previous: Screen?
    private var since = Date()
    private var taps = 0
    private var paused = true

    private var visible: Screen { layers.last { $0.tab == tab }?.screen ?? tabScreen }

    func start() { guard paused else { return }; paused = false; open(visible) }

    func select(tab: Int, screen: Screen) {
        let moved = tab != self.tab
        self.tab = tab; tabScreen = screen
        refresh(exit: moved ? .tab : .forward)
    }

    func enter(_ id: UUID, _ screen: Screen) {
        layers.removeAll { $0.id == id }
        layers.append(Layer(id: id, screen: screen, tab: tab))
        refresh(exit: .forward)
    }

    func leave(_ id: UUID) {
        layers.removeAll { $0.id == id }
        refresh(exit: .back)
    }

    /// Al salir de la app: cierra la pantalla y devuelve el evento, para guardarlo antes de enviar.
    func pause() -> TelemetryEvent? {
        guard !paused else { return nil }
        paused = true
        return close(.background)
    }

    private func refresh(exit: TelemetryEvent.Exit) {
        guard !paused else { return }
        let next = visible
        guard next != current else { return }
        // Al volver, iOS avisa primero «aparece la de atrás»: es un regreso, no un avance.
        let how: TelemetryEvent.Exit = exit == .forward && next == previous ? .back : exit
        if let e = close(how) { emit(e); previous = current }
        open(next)
    }

    private func open(_ s: Screen) {
        current = s; since = now(); taps = 0; recent = []
        Telemetry.currentScreen = s
    }

    private func close(_ exit: TelemetryEvent.Exit) -> TelemetryEvent? {
        guard let current else { return nil }
        let ms = Int(now().timeIntervalSince(since) * 1000)
        // Menos de 0.3 s: pantalla de paso durante una animación, nadie la miró.
        return ms < 300 ? nil : .screenViewed(current, ms: ms, taps: taps, exit)
    }

    // MARK: Toques repetidos
    /// En estas pantallas tocar muchas veces el mismo sitio es lo normal (pasar estados, acercar el mapa, editar).
    private static let tapsAreNormal: Set<Screen> = [.map, .statusView, .createPost, .photoCapture]
    private var recent: [(p: CGPoint, t: Date)] = []
    private var forgiveUntil = Date.distantPast

    /// 4 toques en el mismo sitio en 2 s: algo no respondió como la persona esperaba.
    func tap(at p: CGPoint) {
        guard !paused, let current else { return }
        taps += 1
        let t = now()
        guard !Self.tapsAreNormal.contains(current), t >= forgiveUntil else { recent = []; return }
        recent = recent.filter { t.timeIntervalSince($0.t) <= 2 && hypot($0.p.x - p.x, $0.p.y - p.y) <= 44 } + [(p, t)]
        if recent.count == 4 { emit(.rapidTaps(current)) }
    }

    /// Botones + y −: tocar seguido es usarlos bien.
    func stepperTap() { recent = []; forgiveUntil = now().addingTimeInterval(1) }
}

// MARK: – En las pantallas

private struct TracksScreen: ViewModifier {
    let screen: TelemetryEvent.Screen
    @State private var id = UUID()
    func body(content: Content) -> some View {
        content
            .onAppear { if Telemetry.isOn { ScreenTime.shared.enter(id, screen) } }
            .onDisappear { if Telemetry.isOn { ScreenTime.shared.leave(id) } }
    }
}

extension View {
    /// Mide el tiempo en esta pantalla. Solo para pantallas que se abren encima de una
    /// pestaña; las cuatro pestañas se miden solas.
    func tracksScreen(_ screen: TelemetryEvent.Screen) -> some View { modifier(TracksScreen(screen: screen)) }
}

/// Cuenta los toques de la ventana sin quitárselos a nadie.
final class TapWatcher: NSObject, UIGestureRecognizerDelegate {
    @MainActor static let shared = TapWatcher()
    static let name = "buddy.tapWatcher"

    @MainActor static func install(in window: UIWindow) {
        guard Telemetry.isOn, !(window.gestureRecognizers ?? []).contains(where: { $0.name == name }) else { return }
        let g = UITapGestureRecognizer(target: shared, action: #selector(tapped(_:)))
        g.name = name
        g.cancelsTouchesInView = false
        g.delaysTouchesEnded = false
        g.delegate = shared
        window.addGestureRecognizer(g)
    }

    @MainActor @objc private func tapped(_ g: UITapGestureRecognizer) { ScreenTime.shared.tap(at: g.location(in: g.view)) }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
