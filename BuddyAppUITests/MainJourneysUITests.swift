import XCTest

/// Ayudas comunes de las pruebas de pantalla tras el rediseño de Inicio (1 Dic 2026):
/// - El buscador de Inicio ahora es un botón "Buscar" que abre la pantalla Buscar
///   (BuscarView); el campo de texto vive en esa pantalla.
/// - Inicio sigue cargado detrás de Buscar y de las otras pestañas: sus textos
///   (por ejemplo "Tienda Rosal") siguen en el árbol. Por eso solo cuenta lo que
///   se puede tocar (isHittable).
/// - Las etiquetas llevan la distancia ("· 692 m") solo si la app tiene ubicación:
///   las pruebas no dependen de ella y funcionan con o sin ubicación.
/// - Para abrir un lugar se usa siempre el mismo camino: Buscar → Tienda Rosal.
/// - Desde el 2 Dic 2026 la ficha del negocio es UNA página (BusinessPageView) sin
///   pestañas Productos / Información / Fotos: se reconoce por "Productos y servicios".
extension XCUIApplication {
    /// El lugar fijo de las pruebas: tiene productos, portada y varias fotos.
    static let testPlace = "Tienda Rosal"

    /// El botón "Buscar" de Inicio: cuando aparece, Inicio está listo.
    var inicioSearchButton: XCUIElement { buttons["Buscar"].firstMatch }

    /// Primer elemento de la consulta que se puede tocar, esperando hasta `timeout`.
    func firstHittable(_ query: XCUIElementQuery, timeout: TimeInterval = 15) -> XCUIElement? {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if let e = query.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return e }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        } while Date() < end
        return nil
    }

    /// Abre la pantalla Buscar desde Inicio y devuelve su campo de texto.
    @discardableResult
    func openSearch(timeout: TimeInterval = 20) -> XCUIElement {
        let button = inicioSearchButton
        XCTAssertTrue(button.waitForExistence(timeout: timeout), "Inicio no mostró el buscador")
        button.tap()
        let field = textFields["¿Qué quieres descubrir?"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "No se abrió la pantalla Buscar")
        return field
    }

    /// Resultado de Buscar ("Tienda Rosal, Productos locales[ · 692 m]") que se puede tocar.
    func searchResult(_ name: String, timeout: TimeInterval = 15) -> XCUIElement? {
        firstHittable(buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(name), ")), timeout: timeout)
    }

    /// Señal de que la página del negocio está abierta (rediseño 2 Dic 2026).
    var businessPageMarker: XCUIElement { staticTexts["Productos y servicios"].firstMatch }

    /// Abre la página de un negocio por Buscar. true si se abrió.
    func openPlace(named name: String = XCUIApplication.testPlace) -> Bool {
        openSearch().typeText(name)
        guard let result = searchResult(name) else { return false }
        result.tap()
        return businessPageMarker.waitForExistence(timeout: 15)
    }
}

/// Recorridos principales en pantalla (paso 6, 20 Nov 2026).
/// Datos REALES del servidor, solo lectura: estas pruebas buscan, abren y
/// miran; nunca guardan, envían ni publican nada.
final class MainJourneysUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-uiTesting"]
        app.launch()
    }

    @discardableResult
    private func search(_ text: String) -> XCUIElement {
        let field = app.openSearch()
        field.typeText(text)
        return field
    }

    private func noPartnerNames(_ screen: String) {
        // "fincas" en minúscula es el sistema del socio; "Fincas" con mayúscula es una
        // categoría real del catálogo (Finca Rosal) y sí puede verse (29 Nov 2026).
        for (word, op) in [("Apartalo", "CONTAINS[c]"), ("Apártalo", "CONTAINS[c]"), ("fincas", "CONTAINS")] {
            let hit = app.descendants(matching: .any).matching(NSPredicate(format: "label \(op) %@", word)).firstMatch
            XCTAssertFalse(hit.exists, "\(screen) muestra \"\(word)\"" + (hit.exists ? " en '\(hit.label)'" : ""))
        }
    }

    /// 1. Inicio carga y la búsqueda encuentra Tienda Rosal (sin tildes ni mayúsculas).
    func test_1_search_findsTiendaRosal() {
        search("TIENDA rosal")
        XCTAssertNotNil(app.searchResult("Tienda Rosal"), "Buscar no encontró Tienda Rosal")
    }

    /// 2. Al abrir un negocio se ve su página con sus productos (antes: la pestaña
    /// Productos elegida; el rediseño del 2 Dic 2026 quitó las pestañas).
    func test_2_openPlace_showsBusinessPageWithProducts() {
        search("tienda rosal")
        guard let result = app.searchResult("Tienda Rosal") else { return XCTFail("Buscar no encontró Tienda Rosal") }
        result.tap()
        XCTAssertTrue(app.businessPageMarker.waitForExistence(timeout: 15), "No se abrió la página del negocio")
        XCTAssertNotNil(app.firstHittable(app.staticTexts.matching(NSPredicate(format: "label == 'Tienda Rosal'")), timeout: 5),
                        "La página no muestra el nombre del negocio")
        noPartnerNames("La página del negocio")
    }

    /// 3. Yo: sin "Perfil de Buddy" ni contadores, y sin nombres de socios.
    func test_3_yo_noBuddyProfileNoPartnerNames() throws {
        let yo = app.buttons["Yo"].firstMatch
        // En modo negocio la pestaña se llama «Negocio» y no hay «Yo» (4 Dic 2026).
        if !yo.waitForExistence(timeout: 20) {
            if app.buttons["Negocio"].firstMatch.exists { throw XCTSkip("La cuenta está en modo negocio: no hay pestaña Yo") }
            XCTFail("No aparece la pestaña Yo")
        }
        yo.tap()
        sleep(2)
        XCTAssertFalse(app.staticTexts["Perfil de Buddy"].exists)
        noPartnerNames("Yo")
    }

    /// 4. Inicio tampoco nombra a los socios.
    func test_4_inicio_noPartnerNames() {
        XCTAssertTrue(app.inicioSearchButton.waitForExistence(timeout: 20))
        noPartnerNames("Inicio")
    }

    /// 5. La búsqueda sin resultados no rompe nada y se puede limpiar.
    func test_5_searchNoResults_staysUsable() {
        let field = search("zzqxw")
        sleep(2)
        XCTAssertNil(app.searchResult("Tienda Rosal", timeout: 2))
        XCTAssertTrue(field.exists)
        let clear = app.buttons["Borrar búsqueda"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 5), "No hay botón para limpiar la búsqueda")
        clear.tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 3), "La búsqueda no se limpió")
    }
}

/// De punta a punta, como un visitante (Keyla, 2 Dic 2026: "watch a business, open the
/// product, ask for the product"): Inicio → Buscar → negocio → producto → cantidad →
/// botón «Pedir por chat» con el total correcto. Se detiene ANTES de tocarlo: abrir el
/// chat ya crea una conversación real con el negocio en el servidor (solo lectura).
final class VisitorOrderJourneyUITests: XCTestCase {
    /// "Pedir por chat · S/ 80" → 80
    private func amount(_ label: String) -> Double? {
        guard let r = label.range(of: #"S/\s?[0-9]+([.,][0-9]+)?"#, options: .regularExpression) else { return nil }
        let n = label[r].dropFirst(2).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        return Double(n)
    }

    func test_visitor_findsBusiness_opensProduct_readyToOrder() {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTesting"]
        app.launch()
        XCTAssertTrue(app.openPlace(), "No se abrió la página de Tienda Rosal")

        // Un producto con un solo precio ("Miel pura, 1 L, S/ 40"), no uno con varias presentaciones.
        let products = app.buttons.matching(NSPredicate(
            format: "label CONTAINS ', S/ ' AND NOT label CONTAINS 'presentaciones'"))
        // La barra fija de abajo ("Tienda Rosal · Escribir") tapa el final de la pantalla: se sube
        // un poco y se toca un producto que quede por encima de ella (si no, el toque cae en
        // «Escribir»).
        _ = products.firstMatch.waitForExistence(timeout: 10)
        app.swipeUp()
        let safeBottom = app.frame.maxY - 170
        guard let product = products.allElementsBoundByIndex.first(where: { $0.isHittable && $0.frame.maxY < safeBottom }),
              let price = amount(product.label) else {
            return XCTFail("La página no muestra un producto con precio")
        }
        let name = product.label.components(separatedBy: ", ").first ?? product.label
        product.tap()

        let order = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Pedir por chat'")).firstMatch
        XCTAssertTrue(order.waitForExistence(timeout: 10), "\(name) no ofrece «Pedir por chat»")
        XCTAssertEqual(amount(order.label), price, "Total con 1 unidad: \(order.label)")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Pagas directamente al negocio'")).firstMatch.exists,
                      "Falta el aviso de cómo se paga")

        // Cantidad 2: el botón muestra el doble.
        let qty = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Cantidad'")).firstMatch
        XCTAssertTrue(qty.waitForExistence(timeout: 5), "No hay selector de cantidad")
        // En iPhone no existe increment(): el control oculta sus botones a VoiceOver
        // (un solo elemento ajustable), así que se toca su lado derecho, el "+".
        qty.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        XCTAssertEqual(qty.value as? String, "2", "La cantidad no subió a 2")
        XCTAssertEqual(amount(order.label), price * 2, "Total con 2 unidades: \(order.label)")
        // No se toca «Pedir por chat»: abriría una conversación real con el negocio.
    }
}
