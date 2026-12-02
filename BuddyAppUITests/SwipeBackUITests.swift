import XCTest

/// Deslizar a la derecha vuelve atrás en toda la app (Keyla, 21 Nov 2026).
final class SwipeBackUITests: XCTestCase {
    /// Abre Tienda Rosal por Buscar (rediseño 1 Dic 2026). Devuelve su nombre ("" si no se abrió).
    /// Al tocar un resultado, Buscar se cierra e Inicio abre la ficha: volver lleva a Inicio.
    private func openPlace(_ app: XCUIApplication) -> String {
        app.launchArguments += ["-uiTesting"]
        app.launch()
        return app.openPlace() ? XCUIApplication.testPlace : ""
    }
    private func backOnInicio(_ app: XCUIApplication) -> Bool {
        app.businessPageMarker.waitForNonExistence(timeout: 5) && app.inicioSearchButton.exists
    }

    func test_swipeFromLeftEdge_onMap_goesBack() {
        let app = XCUIApplication()
        XCTAssertFalse(openPlace(app).isEmpty, "No se abrió la ficha del lugar")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.75))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.75)))
        XCTAssertTrue(backOnInicio(app), "Deslizar desde el borde no volvió")
    }

    // Retirada el 2 Dic 2026 (Keyla: "Yes, retire it"): test_swipeRight_onInfoPanel_goesBack
    // deslizaba sobre el panel de información encima del mapa de la ficha. La página del
    // negocio del rediseño (BusinessPageView) ya no tiene ese panel; volver desde el borde
    // lo comprueba la prueba de arriba.
}
