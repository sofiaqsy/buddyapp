import XCTest

/// Desde el rediseño de Comunidad (1 Dic 2026) tocar un trip de "Recientes" abre
/// la página Publicación, y su foto abre un visor con SOLO ese trip. El visor que
/// pasa de una publicación a otra se abre desde "Ver todos en <destino>": estas
/// pruebas entran por ahí. Devuelve el botón Cerrar del visor.
private func openViewerFromFirstTrip(_ app: XCUIApplication) -> XCUIElement {
    let tab = app.buttons["Comunidad"].firstMatch
    XCTAssertTrue(tab.waitForExistence(timeout: 25))
    tab.tap()
    let verTodos = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ver todos en '")).firstMatch
    XCTAssertTrue(verTodos.waitForExistence(timeout: 25), "Comunidad sin 'Ver todos en <destino>'")
    verTodos.tap()
    XCTAssertTrue(app.buttons["Volver a Comunidad"].firstMatch.waitForExistence(timeout: 10), "No se abrió Ver todos")
    // Comunidad sigue cargada detrás con sus propios "Trip de ...": se toma uno tocable.
    let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Trip de '")).allElementsBoundByIndex
        .first { $0.isHittable }
    XCTAssertNotNil(card, "Ver todos sin publicaciones")
    card?.tap()
    let close = app.buttons["Cerrar"].firstMatch
    XCTAssertTrue(close.waitForExistence(timeout: 10), "No se abrió el visor")
    return close
}

/// Publicaciones seguidas (Keyla, 21 Nov 2026): en el visor, deslizar después
/// de la última foto pasa a la siguiente publicación. Solo lectura.
final class StoryViewerUITests: XCTestCase {
    func test_swipePastLastPhoto_opensNextPublication() {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTesting"]
        app.launch()
        let close = openViewerFromFirstTrip(app)
        func header() -> String {
            // Autor + "destino · n de m" de la publicación que se ve.
            app.staticTexts.allElementsBoundByIndex.prefix(6).map(\.label).joined(separator: "|")
        }
        let first = header()
        var changed = false
        for _ in 0..<25 {
            app.swipeLeft()
            if !close.exists { break }   // se cerró al final de la lista
            if header() != first { changed = true; break }
        }
        let a = XCTAttachment(string: "inicio: \(first)"); a.lifetime = .keepAlways; add(a)
        XCTAssertTrue(changed, "Deslizar no pasó a otra publicación")
    }

    /// Deslizar hacia arriba salta al siguiente trip (idea de Keyla, 21 Nov 2026).
    func test_swipeUp_jumpsToNextTrip() {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTesting"]
        app.launch()
        let close = openViewerFromFirstTrip(app)
        let before = app.staticTexts.allElementsBoundByIndex.prefix(2).map(\.label)
        app.swipeUp()
        sleep(1)
        XCTAssertTrue(close.exists, "Deslizar hacia arriba no debe cerrar")
        let after = app.staticTexts.allElementsBoundByIndex.prefix(2).map(\.label)
        XCTAssertNotEqual(before, after, "Arriba no pasó al siguiente trip")
    }
}

/// El mismo comportamiento en las fotos de un lugar (Keyla, 21 Nov 2026):
/// de lado cambia de foto y se puede hacer zoom. Solo lectura.
final class PlacePhotoViewerUITests: XCTestCase {
    /// Abre la foto de portada de Tienda Rosal (tiene portada y varias fotos).
    /// Desde el rediseño (1 Dic 2026) los primeros negocios de Inicio pueden no
    /// tener fotos y ya no hay identificadores placeCard / placePhoto: se entra
    /// por Buscar, como en los recorridos principales.
    private func openPlacePhotos(_ app: XCUIApplication) -> Bool {
        app.launchArguments += ["-uiTesting"]
        app.launch()
        app.openSearch().typeText("Tienda Rosal")
        let result = app.searchResult("Tienda Rosal")
        guard result.waitForExistence(timeout: 15) else { return false }
        result.tap()
        let fotos = app.buttons["Fotos"].firstMatch
        guard fotos.waitForExistence(timeout: 15) else { return false }
        fotos.tap()
        let photo = app.buttons["Foto de portada"].firstMatch
        guard photo.waitForExistence(timeout: 10) else { return false }
        photo.tap()
        return app.buttons["Cerrar"].firstMatch.waitForExistence(timeout: 10)
    }

    func test_swipeSideways_changesPhoto() throws {
        let app = XCUIApplication()
        let counter = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "^[0-9]+ de [0-9]+$")).firstMatch
        guard openPlacePhotos(app), counter.waitForExistence(timeout: 4) else {
            throw XCTSkip("Tienda Rosal no tiene más de una foto")
        }
        let before = counter.label
        app.swipeLeft()
        sleep(1)
        XCTAssertNotEqual(counter.label, before, "Deslizar de lado no cambió la foto")
    }

    func test_pinch_zooms_andHidesBars() throws {
        let app = XCUIApplication()
        guard openPlacePhotos(app) else { throw XCTSkip("Tienda Rosal no tiene fotos") }
        let close = app.buttons["Cerrar"].firstMatch
        XCTAssertTrue(close.isHittable)
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Foto")).firstMatch.pinch(withScale: 3, velocity: 2)
        sleep(1)
        XCTAssertFalse(close.isHittable, "Con zoom las barras se ocultan")
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Foto")).firstMatch.doubleTap()   // vuelve al tamaño normal
        sleep(1)
        XCTAssertTrue(close.isHittable)
    }
}

/// Abajo siempre cierra, también después de pasar a otra publicación (Keyla, 21 Nov 2026).
final class StoryViewerCloseUITests: XCTestCase {
    func test_swipeDown_closes_evenOnALaterPublication() {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTesting"]
        app.launch()
        let close = openViewerFromFirstTrip(app)
        app.swipeUp()            // ahora en la segunda publicación
        sleep(1)
        XCTAssertTrue(close.exists)
        app.swipeDown()
        sleep(1)
        XCTAssertFalse(close.exists, "Deslizar hacia abajo debe cerrar el visor")
    }
}

/// Volver de otra pantalla (antes el mapa, ahora "Ver todos") no recarga Comunidad ni cambia el orden (Keyla, 21 Nov 2026).
final class CommunityStableUITests: XCTestCase {
    func test_backFromMap_keepsOrder() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTesting"]
        app.launch()
        let tab = app.buttons["Comunidad"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 25))
        tab.tap()
        let cards = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Trip de '"))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 25))
        sleep(4)   // deja terminar las páginas extra
        func order() -> [String] { cards.allElementsBoundByIndex.prefix(8).map(\.label) }
        let before = order()
        // Desde el rediseño (1 Dic 2026) la fila del destino es "Ver todos en <destino>".
        let header = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ver todos en '")).firstMatch
        guard header.waitForExistence(timeout: 5) else { throw XCTSkip("Sin fila 'Ver todos en <destino>'") }
        header.tap()
        sleep(3)
        let volver = app.buttons["Volver a Comunidad"].firstMatch
        volver.exists ? volver.tap() : app.swipeRight()
        let back = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Trip de '")).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10), "No volvió a Comunidad")
        sleep(3)
        XCTAssertEqual(order(), before, "El orden de Comunidad cambió al volver del mapa")
    }
}

/// ESTÁNDAR DE PUBLICACIÓN (Keyla, 1 Dic 2026: "the same structure for all
/// publications, we want standards"). Toda publicación, se abra desde donde se
/// abra, muestra la misma página "Publicación" (TripCommentsView): volver, foto
/// a pantalla completa, Me gusta, Comentarios, Guardar, Compartir y la sección
/// "Comentarios · n". Nunca salta directo al visor de pantalla completa.
/// Solo lectura: abre y mira, no toca Me gusta, Guardar, Seguir ni comenta.
final class PublicationStandardUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-uiTesting"]
        app.launch()
    }

    /// Primer elemento tocable de la consulta (lo que está detrás no cuenta).
    private func firstHittable(_ q: XCUIElementQuery, timeout: TimeInterval = 15) -> XCUIElement? {
        _ = q.firstMatch.waitForExistence(timeout: timeout)
        return q.allElementsBoundByIndex.first { $0.isHittable }
    }
    private func trips(_ format: String = "label BEGINSWITH 'Trip de '") -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: format))
    }
    private func openComunidad() {
        let tab = app.buttons["Comunidad"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 25))
        tab.tap()
    }

    /// La comprobación única del estándar.
    private func assertStandardPublication(from origin: String, file: StaticString = #filePath, line: UInt = #line) {
        let photo = app.buttons["Ver foto en pantalla completa"].firstMatch
        let opened = photo.waitForExistence(timeout: 10)
        if !opened || app.buttons["Cerrar"].firstMatch.exists {
            let a = XCTAttachment(screenshot: app.screenshot()); a.name = "no-estandar-\(origin)"; a.lifetime = .keepAlways; add(a)
        }
        XCTAssertFalse(app.buttons["Cerrar"].firstMatch.exists,
                       "\(origin): abrió el visor de pantalla completa en vez de la página Publicación", file: file, line: line)
        XCTAssertTrue(opened, "\(origin): no abrió la página Publicación", file: file, line: line)
        guard opened else { return }
        let parts: [(String, XCUIElementQuery)] = [
            ("volver", app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Volver'"))),
            ("Me gusta", app.buttons.matching(NSPredicate(format: "label == 'Me gusta'"))),
            ("Comentarios", app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Comentarios, '"))),
            ("Guardar", app.buttons.matching(NSPredicate(format: "label == 'Guardar'"))),
            ("Compartir", app.buttons.matching(NSPredicate(format: "label == 'Compartir'"))),
        ]
        let missing = parts.filter { p in !p.1.allElementsBoundByIndex.contains { $0.isHittable } }.map(\.0)
        XCTAssertTrue(missing.isEmpty, "\(origin): a la publicación le falta \(missing.joined(separator: ", "))", file: file, line: line)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Comentarios · '")).firstMatch.exists,
                      "\(origin): falta la sección de comentarios", file: file, line: line)
    }

    /// A. Comunidad → Recientes.
    func test_A_recientes() {
        openComunidad()
        guard let card = firstHittable(trips("label BEGINSWITH 'Trip de ' AND label CONTAINS ' en '")) else {
            return XCTFail("Recientes sin publicaciones")
        }
        card.tap()
        assertStandardPublication(from: "Recientes")
    }

    /// B. Comunidad → fila "Fotos de <destino>" (tarjetas pequeñas).
    func test_B_filaDeDestino() {
        openComunidad()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ver todos en '")).firstMatch.waitForExistence(timeout: 20))
        app.swipeUp()
        sleep(1)
        guard let card = firstHittable(trips("label BEGINSWITH 'Trip de ' AND NOT label CONTAINS ' en '")) else {
            return XCTFail("Sin tarjetas de destino")
        }
        card.tap()
        assertStandardPublication(from: "Fila de destino")
    }

    /// C. Comunidad → "Ver todos en <destino>".
    func test_C_verTodos() {
        openComunidad()
        let ver = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ver todos en '")).firstMatch
        XCTAssertTrue(ver.waitForExistence(timeout: 20))
        ver.tap()
        XCTAssertTrue(app.buttons["Volver a Comunidad"].firstMatch.waitForExistence(timeout: 10))
        guard let card = firstHittable(trips()) else { return XCTFail("Ver todos sin publicaciones") }
        card.tap()
        assertStandardPublication(from: "Ver todos")
    }

    /// D. Perfil de un viajero (desde su nombre en "Ver todos").
    func test_D_perfilDeViajero() throws {
        openComunidad()
        let ver = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ver todos en '")).firstMatch
        XCTAssertTrue(ver.waitForExistence(timeout: 20))
        ver.tap()
        XCTAssertTrue(app.buttons["Volver a Comunidad"].firstMatch.waitForExistence(timeout: 10))
        guard let card = firstHittable(trips()) else { return XCTFail("Ver todos sin publicaciones") }
        let author = String(card.label.dropFirst("Trip de ".count))
        guard let name = firstHittable(app.buttons.matching(NSPredicate(format: "label == %@", author)), timeout: 5) else {
            throw XCTSkip("Sin botón con el nombre del autor")
        }
        name.tap()
        let header = app.staticTexts["Trips publicados"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10), "No se abrió el perfil")
        // Las tarjetas de "Trips publicados" no son botones ni tienen nombre para
        // VoiceOver (hallazgo 1 Dic 2026): se toca la primera, justo bajo el título.
        let trip = header.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 40, dy: header.frame.height + 80))
        trip.tap()
        assertStandardPublication(from: "Perfil de viajero")
    }

    /// E. Ficha de un negocio → Fotos → De viajeros.
    func test_E_fotosDeViajerosDeUnLugar() throws {
        app.openSearch().typeText("Tienda Rosal")
        let result = app.searchResult("Tienda Rosal")
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        result.tap()
        let fotos = app.buttons["Fotos"].firstMatch
        XCTAssertTrue(fotos.waitForExistence(timeout: 15))
        fotos.tap()
        let chip = app.buttons["De viajeros"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        chip.tap()
        sleep(2)
        // Las fotos de viajeros no tienen nombre para VoiceOver (otro hallazgo): se toma la primera sin etiqueta.
        guard let photo = firstHittable(app.scrollViews.buttons.matching(NSPredicate(format: "label == ''")), timeout: 5) else {
            throw XCTSkip("Tienda Rosal sin fotos de viajeros")
        }
        photo.tap()
        assertStandardPublication(from: "Fotos de viajeros de un lugar")
    }
}
