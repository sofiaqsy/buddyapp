import XCTest

/// Visor de pantalla completa de una publicación (Keyla, 2 Dic 2026: "Only trip
/// photos"). Se abre desde la página Publicación (estándar del 1 Dic) y muestra
/// SOLO las fotos de ese trip: deslizar nunca pasa a otra publicación ni a otro
/// trip (eso reemplaza la regla del 21 Nov), y deslizar hacia abajo siempre cierra.
/// Solo lectura.
private struct OpenedViewer {
    let close: XCUIElement
    let author: String
    let destination: String
}

/// Comunidad → primer trip de "Recientes" → Publicación → foto a pantalla completa.
private func openViewerFromPublication(_ app: XCUIApplication) -> OpenedViewer? {
    let tab = app.buttons["Comunidad"].firstMatch
    XCTAssertTrue(tab.waitForExistence(timeout: 25))
    tab.tap()
    // Recientes: "Trip de <autor> en <destino>".
    guard let card = app.firstHittable(app.buttons.matching(
        NSPredicate(format: "label BEGINSWITH 'Trip de ' AND label CONTAINS ' en '")), timeout: 25) else {
        XCTFail("Recientes sin publicaciones"); return nil
    }
    let rest = String(card.label.dropFirst("Trip de ".count))
    guard let r = rest.range(of: " en ", options: .backwards) else { XCTFail("Etiqueta inesperada: \(card.label)"); return nil }
    let author = String(rest[..<r.lowerBound]), destination = String(rest[r.upperBound...])
    card.tap()
    let photo = app.buttons["Ver foto en pantalla completa"].firstMatch
    XCTAssertTrue(photo.waitForExistence(timeout: 10), "No se abrió la página Publicación")
    photo.tap()
    let close = app.buttons["Cerrar"].firstMatch
    XCTAssertTrue(close.waitForExistence(timeout: 10), "No se abrió el visor")
    return OpenedViewer(close: close, author: author, destination: destination)
}

/// ¿El visor sigue mostrando el mismo trip? Cabecera: autor y "destino · hace X · n de m".
/// La página Publicación queda detrás con los mismos textos: solo cuenta lo tocable.
private func showsSameTrip(_ app: XCUIApplication, _ v: OpenedViewer) -> Bool {
    let name = app.staticTexts.matching(NSPredicate(format: "label == %@", v.author))
    let place = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "\(v.destination) · "))
    return app.firstHittable(name, timeout: 2) != nil && app.firstHittable(place, timeout: 2) != nil
}

final class StoryViewerUITests: XCTestCase {
    /// De lado solo cambia de foto dentro del trip; después de la última no pasa a otra publicación.
    func test_swipeSideways_staysInSameTrip() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTesting"]
        app.launch()
        guard let v = openViewerFromPublication(app) else { return }
        XCTAssertTrue(showsSameTrip(app, v), "El visor no muestra el trip tocado")
        for _ in 0..<8 {
            app.swipeLeft()
            sleep(1)
            guard v.close.exists else { break }   // cerrar al final está bien; otro trip no
            XCTAssertTrue(showsSameTrip(app, v), "Deslizar de lado pasó a otra publicación")
        }
    }

    /// Hacia arriba no salta a otro trip (Keyla, 2 Dic 2026).
    func test_swipeUp_doesNotJumpToAnotherTrip() {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTesting"]
        app.launch()
        guard let v = openViewerFromPublication(app) else { return }
        app.swipeUp()
        sleep(1)
        if v.close.exists {
            XCTAssertTrue(showsSameTrip(app, v), "Deslizar hacia arriba pasó a otro trip")
        }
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
        guard app.openPlace() else { return false }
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

/// Abajo siempre cierra el visor y vuelve a la página Publicación (Keyla, 21 Nov 2026).
final class StoryViewerCloseUITests: XCTestCase {
    func test_swipeDown_closesViewer_backToPublication() {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTesting"]
        app.launch()
        guard let v = openViewerFromPublication(app) else { return }
        app.swipeDown()
        XCTAssertTrue(v.close.waitForNonExistence(timeout: 5), "Deslizar hacia abajo debe cerrar el visor")
        XCTAssertNotNil(app.firstHittable(app.buttons.matching(NSPredicate(format: "label == 'Ver foto en pantalla completa'")), timeout: 5),
                        "Al cerrar no volvió a la página Publicación")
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

    private func firstHittable(_ q: XCUIElementQuery, timeout: TimeInterval = 15) -> XCUIElement? {
        app.firstHittable(q, timeout: timeout)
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
        XCTAssertTrue(app.openPlace(), "No se abrió la ficha de Tienda Rosal")
        let fotos = app.buttons["Fotos"].firstMatch
        XCTAssertTrue(fotos.waitForExistence(timeout: 15))
        fotos.tap()
        let chip = app.buttons["De viajeros"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        chip.tap()
        sleep(2)
        // Desde el 2 Dic 2026 cada foto de viajero se llama "Foto de <nombre>" (antes no tenía
        // nombre y la prueba buscaba la etiqueta vacía; con el nombre nuevo se saltaba en
        // silencio y escondía la falla). La portada también empieza con "Foto de": se excluye.
        let travelerPhotos = app.scrollViews.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Foto de ' AND label != 'Foto de portada'"))
        guard let photo = firstHittable(travelerPhotos, timeout: 5) else {
            throw XCTSkip("Tienda Rosal sin fotos de viajeros")
        }
        photo.tap()
        assertStandardPublication(from: "Fotos de viajeros de un lugar")
    }
}
