import XCTest

/// Pestañas en fila (TabPager, ScrollView con paginado nativo). Cada prueba mira qué
/// página está de verdad en pantalla, no qué botón está marcado (3 Dic 2026):
/// el error del 3 Dic dejaba la barra marcada mientras la página no se movía.
/// Datos REALES, solo lectura: nada se guarda ni se publica.
final class TabPagerUITests: XCTestCase {
    private var app: XCUIApplication!

    private enum Tab: Int, CaseIterable {
        case inicio, comunidad, conexiones, yo
        var label: String { ["Inicio", "Comunidad", "Conexiones", "Yo"][rawValue] }
    }

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-uiTesting"]
        app.launch()
        XCTAssertTrue(app.inicioSearchButton.waitForExistence(timeout: 20), "Inicio no cargó")
    }

    // MARK: Ayudas

    private func page(_ tab: Tab) -> XCUIElement { app.descendants(matching: .any)["tabPage-\(tab.rawValue)"] }

    /// La página ocupa la pantalla (su borde izquierdo en 0, con 2 pt de margen).
    private func isShown(_ tab: Tab) -> Bool {
        let p = page(tab)
        return p.exists && abs(p.frame.minX - app.frame.minX) < 2
    }

    private func waitShown(_ tab: Tab, timeout: TimeInterval = 3) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if isShown(tab) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < end
        return false
    }

    private func tapTab(_ tab: Tab) {
        // El botón de la barra (la etiqueta puede llevar "1 sin leer", etc.).
        let b = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", tab.label))
            .allElementsBoundByIndex.last(where: { $0.isHittable && $0.frame.minY > app.frame.height * 0.85 })
        XCTAssertNotNil(b, "No se encontró la pestaña \(tab.label)")
        b?.tap()
    }

    private func assertGo(_ tab: Tab, _ msg: String = "", line: UInt = #line) {
        tapTab(tab)
        XCTAssertTrue(waitShown(tab), "La pestaña \(tab.label) no se mostró. \(msg)", line: line)
    }

    /// Abre un lugar desde Inicio y vuelve con el botón de atrás.
    private func openPlaceAndGoBack() {
        XCTAssertTrue(app.openPlace(), "No se abrió la ficha del lugar")
        let back = app.firstHittable(app.buttons.matching(NSPredicate(format: "label IN %@", ["Atrás", "Volver"])), timeout: 5)
        XCTAssertNotNil(back, "No hay botón de atrás en la ficha")
        back?.tap()
        XCTAssertTrue(app.businessPageMarker.waitForNonExistence(timeout: 5), "No volvió de la ficha")
    }

    private func swipePager(left: Bool) {
        let y = 0.14 // zona del título: a media pantalla hay carruseles, que se quedan el gesto (correcto)
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.85 : 0.15, dy: y))
        let b = app.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.15 : 0.85, dy: y))
        a.press(forDuration: 0.02, thenDragTo: b, withVelocity: .fast, thenHoldForDuration: 0)
    }

    // MARK: Pruebas

    func test_tapEveryTab_inBothOrders() {
        XCTAssertTrue(waitShown(.inicio))
        for t in [Tab.comunidad, .conexiones, .yo, .comunidad, .inicio, .yo, .inicio] { assertGo(t) }
    }

    func test_tapCurrentTab_staysOnIt() {
        assertGo(.comunidad)
        tapTab(.comunidad)
        XCTAssertTrue(waitShown(.comunidad), "Re-tocar Comunidad la sacó de pantalla")
    }

    /// El error del 3 Dic: tras abrir un lugar y volver, Comunidad no respondía.
    func test_backFromPlace_thenComunidad_responds_repeatedly() {
        for round in 1...3 {
            openPlaceAndGoBack()
            assertGo(.comunidad, "Ronda \(round), tras volver de la ficha")
            assertGo(.inicio, "Ronda \(round)")
        }
    }

    /// Tocar Comunidad apenas se toca atrás, sin esperar a que termine la vuelta.
    func test_backFromPlace_immediateComunidad_neverSticks() {
        XCTAssertTrue(app.openPlace(), "No se abrió la ficha del lugar")
        app.firstHittable(app.buttons.matching(NSPredicate(format: "label IN %@", ["Atrás", "Volver"])), timeout: 5)?.tap()
        tapTab(.comunidad)
        // El primer toque puede caer durante la vuelta; el segundo tiene que llegar siempre.
        if !waitShown(.comunidad) { tapTab(.comunidad) }
        XCTAssertTrue(waitShown(.comunidad), "Comunidad quedó trabada tras volver")
        assertGo(.inicio)
    }

    func test_rapidTaps_lastOneWins() {
        tapTab(.comunidad); tapTab(.yo); tapTab(.inicio); tapTab(.comunidad)
        XCTAssertTrue(waitShown(.comunidad, timeout: 4), "Tras toques rápidos no quedó la última pestaña")
        tapTab(.yo); tapTab(.comunidad)
        XCTAssertTrue(waitShown(.comunidad, timeout: 4))
        assertGo(.inicio)
    }

    func test_swipeBetweenTabs_andBoundaries() {
        XCTAssertTrue(waitShown(.inicio))
        swipePager(left: false)   // antes de la primera: se queda
        XCTAssertTrue(waitShown(.inicio), "Inicio se movió más allá del borde")
        swipePager(left: true)
        XCTAssertTrue(waitShown(.comunidad), "Deslizar no llevó a Comunidad")
        swipePager(left: false)
        XCTAssertTrue(waitShown(.inicio), "Deslizar no volvió a Inicio")
        // Después de deslizar, la barra sigue respondiendo.
        assertGo(.yo); assertGo(.comunidad); assertGo(.inicio)
    }
}
