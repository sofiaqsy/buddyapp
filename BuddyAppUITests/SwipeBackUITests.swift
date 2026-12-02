import XCTest

/// Deslizar a la derecha vuelve atrás en toda la app (Keyla, 21 Nov 2026).
final class SwipeBackUITests: XCTestCase {
    /// Abre el primer negocio de Inicio y devuelve su nombre ("" si no se abrió).
    private func openPlace(_ app: XCUIApplication) -> String {
        app.launchArguments += ["-uiTesting"]
        app.launch()
        let row = app.businessRows.firstMatch
        guard row.waitForExistence(timeout: 25) else { return "" }
        let name = row.label.components(separatedBy: ", ").first ?? ""
        row.tap()
        return app.buttons["Productos"].firstMatch.waitForExistence(timeout: 15) ? name : ""
    }
    private func backOnInicio(_ app: XCUIApplication) -> Bool {
        app.inicioSearchButton.waitForExistence(timeout: 5) && !app.buttons["Productos"].firstMatch.exists
    }

    func test_swipeFromLeftEdge_onMap_goesBack() {
        let app = XCUIApplication()
        XCTAssertFalse(openPlace(app).isEmpty, "No se abrió la ficha del lugar")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.75))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.75)))
        XCTAssertTrue(backOnInicio(app), "Deslizar desde el borde no volvió")
    }

    func test_swipeRight_onInfoPanel_goesBack() {
        let app = XCUIApplication()
        let name = openPlace(app)
        XCTAssertFalse(name.isEmpty, "No se abrió la ficha del lugar")
        // Sobre la cabecera del panel (nombre): ahí cuenta el gesto (29 Nov 2026).
        // Desde el rediseño la cabecera está arriba: se busca el nombre en pantalla.
        // Inicio sigue cargado detrás con el mismo nombre: se toma el que está en pantalla.
        let header = app.staticTexts.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex
            .first { app.frame.contains($0.frame) && $0.frame.midY < app.frame.height / 2 }
        let dy = header.map { $0.frame.midY / app.frame.height } ?? 0.2
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: dy))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: dy)))
        XCTAssertTrue(backOnInicio(app), "Deslizar en el panel de información no volvió")
    }
}
