import XCTest

/// Recorrido del alta de negocio para revisión UX (Keyla, 21 Nov 2026).
/// Solo mira y saca capturas: NUNCA toca "Crear negocio" (crearía datos en el
/// sistema de negocios, que no es nuestro).
final class BusinessFlowTourUITests: XCTestCase {
    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    func test_tour() {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTesting"]
        app.launch()
        let yo = app.buttons["Yo"].firstMatch
        XCTAssertTrue(yo.waitForExistence(timeout: 25)); yo.tap(); sleep(3)
        shot(app, "1-yo")
        let menu = app.buttons["Opciones de cuenta"].firstMatch
        guard menu.waitForExistence(timeout: 10) else { shot(app, "x-no-menu"); return }
        menu.tap(); sleep(1); shot(app, "2-menu")
        let cambiar = app.buttons["Cambiar de cuenta"].firstMatch
        if cambiar.waitForExistence(timeout: 3) { cambiar.tap(); sleep(2); shot(app, "s-switcher")
            let personal = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'viajero' OR label CONTAINS[c] 'personal'")).firstMatch
            if personal.exists { personal.tap(); sleep(4) } else { return }
            let yo = app.buttons["Yo"].firstMatch; if yo.waitForExistence(timeout: 10) { yo.tap(); sleep(3) }
            for _ in 0..<2 { app.swipeUp(); sleep(1) }
            let entry = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Tienes un negocio'")).firstMatch
            guard entry.waitForExistence(timeout: 5) else { shot(app, "x-sin-entrada"); return }
            shot(app, "r-entrada"); entry.tap(); sleep(5); shot(app, "b-paso1")
            let noFijo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'No tengo local fijo'")).firstMatch
            if noFijo.waitForExistence(timeout: 5) { noFijo.tap(); sleep(2); shot(app, "c-paso2") }
            app.textFields.firstMatch.tap(); app.textFields.firstMatch.typeText("Mi café")
            app.buttons["Cafeterías"].firstMatch.tap(); sleep(1); shot(app, "d-paso2-lleno")
            app.buttons["Continuar"].firstMatch.tap(); sleep(2); shot(app, "e-paso3")
            return
        }
        let crear = app.buttons["Crear o vincular negocio"].firstMatch
        guard crear.waitForExistence(timeout: 5) else { return }
        crear.tap(); sleep(4); shot(app, "3-link")
        // Siguientes pantallas que se vean (sin enviar nada)
        for label in ["Crear un negocio nuevo", "Crear negocio nuevo", "Crear negocio", "Nuevo negocio"] {
            let b = app.buttons[label].firstMatch
            if b.exists && label != "Crear negocio" { b.tap(); sleep(3); shot(app, "4-register"); break }
        }
        app.swipeUp(); sleep(1); shot(app, "5-register-bottom")
    }
}

/// Capturas del nuevo alta en 3 pasos y de "Ubicaciones" como tarjetas de Inicio.
/// Nunca toca "Crear negocio".
final class NewBusinessFlowTourUITests: XCTestCase {
    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    func test_tour() {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTesting"]
        app.launch()
        let tab = app.buttons["Negocio"].firstMatch.exists ? app.buttons["Negocio"].firstMatch : app.buttons["Yo"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 25)); tab.tap(); sleep(3)
        for _ in 0..<3 { app.swipeUp(); sleep(1) }
        shot(app, "a-ubicaciones")
        app.swipeDown(); app.swipeDown(); app.swipeDown(); sleep(1)
        let menu = app.buttons["Opciones de cuenta"].firstMatch.exists ? app.buttons["Opciones de cuenta"].firstMatch : app.buttons["Más opciones"].firstMatch
        if menu.exists { menu.tap(); sleep(1) }
        let crear = app.buttons["Crear o vincular negocio"].firstMatch
        guard crear.waitForExistence(timeout: 5) else { shot(app, "x-sin-menu"); return }
        crear.tap(); sleep(4)
        let otro = app.buttons["Crear otro negocio"].firstMatch
        guard otro.waitForExistence(timeout: 10) else { shot(app, "x-sin-otro"); return }
        otro.tap(); sleep(5); shot(app, "b-paso1")
        let noFijo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'No tengo local fijo'")).firstMatch
        if noFijo.exists { noFijo.tap(); sleep(2); shot(app, "c-paso2") }
        app.textFields.firstMatch.tap(); app.textFields.firstMatch.typeText("Mi café")
        app.buttons["Cafeterías"].firstMatch.tap(); sleep(1); shot(app, "d-paso2-lleno")
        app.buttons["Continuar"].firstMatch.tap(); sleep(2); shot(app, "e-paso3")
    }
}

final class LocationPlusTourUITests: XCTestCase {
    func test_plusOpensMap() throws {
        let app = XCUIApplication(); app.launchArguments += ["-uiTesting"]; app.launch()
        let tab = app.buttons["Negocio"].firstMatch
        // Necesita la cuenta en modo negocio; en modo personal no aplica (29 Nov 2026).
        guard tab.waitForExistence(timeout: 25) else { throw XCTSkip("La cuenta no está en modo negocio") }
        tab.tap(); sleep(3)
        let plus = app.buttons["Agregar ubicación"].firstMatch
        for _ in 0..<4 where !plus.isHittable { app.swipeUp(); sleep(1) }
        guard plus.waitForExistence(timeout: 10) else { return }
        plus.tap(); sleep(6)
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "lista"; a.lifetime = .keepAlways; add(a)
        let first = app.buttons.matching(NSPredicate(format: "label != 'Cancelar' AND label != 'Mi ubicación actual' AND NOT label BEGINSWITH 'Buscar'")).element(boundBy: 1)
        if first.exists { first.tap(); sleep(6) }
        let b = XCTAttachment(screenshot: app.screenshot()); b.name = "foco"; b.lifetime = .keepAlways; add(b)
    }
}

/// E2E de la configuración del negocio contra Inicio (Keyla, 3 Dic 2026):
/// Negocio → panel → Ubicación → Cómo llegar (lee lo configurado y vuelve atrás),
/// luego Inicio → Buscar → la página del mismo negocio, y compara.
/// SOLO LECTURA: nunca toca «Guardar»; datos reales del servidor.
final class BusinessConfigInicioE2EUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication(); app.launchArguments += ["-uiTesting"]; app.launch()
        guard app.buttons["Negocio"].firstMatch.waitForExistence(timeout: 25) else {
            throw XCTSkip("La cuenta no está en modo negocio")
        }
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    private func texts(_ format: String, _ arg: String) -> [String] {
        app.staticTexts.matching(NSPredicate(format: format, arg)).allElementsBoundByIndex
            .filter { $0.exists }.map(\.label)
    }
    private func money(_ s: String) -> String? {
        s.range(of: #"S/\s?[0-9]+([.,][0-9]+)?"#, options: .regularExpression).map { String(s[$0]) }
    }
    /// Vuelve atrás con el botón «Atrás» (sube al inicio de la pantalla para verlo).
    private func back() {
        let b = app.buttons.matching(NSPredicate(format: "label == 'Atrás'"))
        // Espera a que termine la animación o la carga anterior antes de buscar el botón.
        var e = app.firstHittable(b, timeout: 6)
        for _ in 0..<10 where e == nil { app.swipeDown(); usleep(600_000); e = app.firstHittable(b, timeout: 3) }
        if let e { e.tap() } else { XCTFail("No hay botón «Atrás» visible") }
        sleep(2)
    }
    private func scrollUntil(_ e: XCUIElement, max: Int = 8) -> Bool {
        for _ in 0..<max where !(e.exists && e.isHittable) { app.swipeUp(); usleep(600_000) }
        return e.exists && e.isHittable
    }

    func test_configuracionDelNegocio_coincideConLaPaginaEnInicio() throws {
        // 1. Panel del negocio
        app.buttons["Negocio"].firstMatch.tap(); sleep(4); shot("1-panel")
        let entradaRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Entrada'")).firstMatch
        let panelEntrada = entradaRow.waitForExistence(timeout: 8) ? money(entradaRow.label) : nil
        let ubicacion = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ubicación'")).firstMatch
        XCTAssertTrue(scrollUntil(ubicacion), "El panel no muestra la fila Ubicación")
        ubicacion.tap(); sleep(3)
        XCTAssertTrue(app.staticTexts["Ubicaciones"].firstMatch.waitForExistence(timeout: 8), "No abrió Ubicaciones")
        shot("2-ubicaciones")

        // 2. Ubicación → Cómo llegar (lee lo guardado, no guarda)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.59)).tap(); sleep(4); shot("3-ubicacion")
        let comoLlegar = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Cómo llegar'")).firstMatch
        XCTAssertTrue(scrollUntil(comoLlegar, max: 3), "La ubicación no ofrece «Cómo llegar»")
        comoLlegar.tap(); sleep(4)
        XCTAssertTrue(app.staticTexts["Punto de partida"].firstMatch.waitForExistence(timeout: 8), "No abrió «Cómo llegar»")
        shot("4-como-llegar")
        // Nombre del lugar: la tarjeta de «Último paso» (el mismo nombre que ve el viajero).
        let ultimo = app.staticTexts["Último paso"].firstMatch
        XCTAssertTrue(scrollUntil(ultimo, max: 4), "Falta «Último paso»")
        let y0 = ultimo.frame.maxY
        let businessName = app.staticTexts.allElementsBoundByIndex
            .filter { $0.exists && $0.frame.minY > y0 + 25 && $0.frame.minY < y0 + 140 && $0.frame.minX > 80 }
            .first?.label ?? XCUIApplication.testPlace
        // La vista previa «Así lo verán» usa el mismo componente que la página.
        for _ in 0..<6 { app.swipeUp(); usleep(500_000) }
        shot("5-asi-lo-veran")
        let configStart = texts("label BEGINSWITH %@", "Desde ").first { !$0.hasPrefix("Desde dónde") && !$0.contains("S/") }
        let configSteps = texts("label CONTAINS %@", " min").sorted()

        // 3. Atrás hasta el panel, sin bucle
        back(); XCTAssertTrue(comoLlegar.waitForExistence(timeout: 6), "Atrás desde Cómo llegar no volvió a la ubicación")
        back(); XCTAssertTrue(app.staticTexts["Ubicaciones"].firstMatch.waitForExistence(timeout: 6), "Atrás no volvió a Ubicaciones")
        back(); XCTAssertTrue(ubicacion.waitForExistence(timeout: 6), "Atrás no volvió al panel")
        shot("6-panel-de-vuelta")

        // 4. Inicio → página del negocio
        app.buttons["Inicio"].firstMatch.tap(); sleep(3)
        XCTAssertTrue(app.openPlace(named: businessName), "Inicio no abrió la página de \(businessName)")
        shot("7-pagina")
        XCTAssertNotNil(app.firstHittable(app.staticTexts.matching(NSPredicate(format: "label == %@", businessName)), timeout: 5),
                        "La página no muestra el nombre \(businessName)")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Escribir'")).firstMatch.exists,
                       "La página aún muestra la barra «Escribir»")

        if let p = panelEntrada {
            let e = app.staticTexts["Entrada"].firstMatch
            XCTAssertTrue(scrollUntil(e), "El panel tiene Entrada (\(p)) pero la página no")
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", p)).firstMatch.exists,
                          "Entrada en la página no es \(p)")
        }

        let llegar = app.staticTexts["Cómo llegar"].firstMatch
        XCTAssertTrue(scrollUntil(llegar, max: 12), "La página no muestra «Cómo llegar»")
        app.swipeUp(); sleep(1); shot("8-pagina-como-llegar")
        if let s = configStart {
            XCTAssertTrue(app.staticTexts[s].firstMatch.exists, "Punto de partida distinto: configurado «\(s)»")
        }
        let pageSteps = texts("label CONTAINS %@", " min").sorted()
        for step in configSteps {
            XCTAssertTrue(pageSteps.contains(step), "Paso configurado «\(step)» no aparece en la página")
        }

        // 5. Atrás vuelve a Inicio
        back()
        XCTAssertTrue(app.inicioSearchButton.waitForExistence(timeout: 8) || app.textFields["¿Qué quieres descubrir?"].exists,
                      "Atrás desde la página no volvió a Inicio/Buscar")
    }

    // MARK: - Escribe en el negocio real (Keyla, 3 Dic 2026: "in tienda rosal add ... the steps
    // and validate it in Inicio"). Agrega 2 pasos, los ve en Inicio y DEJA TODO COMO ESTABA.

    private func openHowToGet() {
        app.buttons["Negocio"].firstMatch.tap(); sleep(4)
        let ubicacion = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ubicación'")).firstMatch
        XCTAssertTrue(scrollUntil(ubicacion), "El panel no muestra la fila Ubicación")
        ubicacion.tap(); sleep(3)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.59)).tap(); sleep(4)
        let comoLlegar = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Cómo llegar'")).firstMatch
        XCTAssertTrue(scrollUntil(comoLlegar, max: 3), "La ubicación no ofrece «Cómo llegar»")
        comoLlegar.tap()
        XCTAssertTrue(app.staticTexts["Punto de partida"].firstMatch.waitForExistence(timeout: 8), "No abrió «Cómo llegar»")
        sleep(2)
    }
    private func tapHittable(_ q: XCUIElementQuery, _ what: String, scroll: Bool = true) {
        var e = app.firstHittable(q, timeout: 3)
        for _ in 0..<6 where e == nil && scroll { app.swipeUp(); usleep(500_000); e = app.firstHittable(q, timeout: 1) }
        guard let e else { return XCTFail("No encontré \(what)") }
        e.tap(); usleep(800_000)
    }
    private func button(_ label: String) -> XCUIElementQuery { app.buttons.matching(NSPredicate(format: "label == %@", label)) }
    private func addStep(_ what: String, mode: String, minutes: String, cost: String?) {
        tapHittable(button("Agregar paso"), "Agregar paso")
        let field = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields["Ej.: cruza el puente y sube 50 m"]
        XCTAssertTrue(field.waitForExistence(timeout: 6), "No abrió la pantalla del paso"); field.tap(); field.typeText(what)
        app.staticTexts["¿Cómo?"].firstMatch.tap()
        tapHittable(button(mode), mode, scroll: false)
        let min = app.textFields["0"].firstMatch; min.tap(); min.typeText(minutes)
        if let cost { let c = app.textFields["—"].firstMatch; c.tap(); c.typeText(cost) }
        app.staticTexts["Tiempo"].firstMatch.tap(); usleep(500_000)
        tapHittable(button("Agregar paso"), "botón Agregar paso del paso")
        XCTAssertTrue(app.staticTexts["Punto de partida"].firstMatch.waitForExistence(timeout: 6), "No volvió a «Cómo llegar»")
    }
    private func save() {
        tapHittable(button("Guardar cambios"), "Guardar cambios", scroll: false)
        XCTAssertTrue(app.staticTexts["Punto de partida"].firstMatch.waitForNonExistence(timeout: 15), "No se guardó (sigue en «Cómo llegar»)")
    }
    private func backToPanel() { back(); back(); sleep(1) }

    func test_agregarPasos_seVenEnInicio_yLuegoSeQuitan() throws {
        let s1 = "Toma un mototaxi hacia el centro", s2 = "Camina una cuadra por la calle principal"
        openHowToGet()
        // Solo corre si «Cómo llegar» está vacío: así sabemos qué dejar al final.
        guard !app.buttons["Opciones del paso 1"].exists else { throw XCTSkip("Tienda Rosal ya tiene pasos: no se tocan") }
        app.swipeDown()
        tapHittable(button("Terminal de buses"), "Terminal de buses")
        addStep(s1, mode: "Mototaxi", minutes: "10", cost: "5")
        addStep(s2, mode: "A pie", minutes: "5", cost: nil)
        shot("w1-pasos-listos")
        save(); shot("w2-guardado")

        // Restaurar SIEMPRE, aunque falle la validación.
        addTeardownBlock { [self] in
            app.terminate(); app.launch()
            guard app.buttons["Negocio"].firstMatch.waitForExistence(timeout: 25) else { return }
            openHowToGet()
            for _ in 0..<5 {
                let opts = app.buttons["Opciones del paso 1"]
                guard opts.exists else { break }
                tapHittable(app.buttons.matching(NSPredicate(format: "label == 'Opciones del paso 1'")), "menú del paso")
                tapHittable(button("Eliminar paso"), "Eliminar paso", scroll: false)
            }
            app.swipeDown(); app.swipeDown()
            if let t = app.firstHittable(button("Terminal de buses"), timeout: 3), t.isSelected { t.tap() }
            save(); shot("w9-restaurado")
            XCTAssertFalse(app.buttons["Opciones del paso 1"].exists, "No se pudieron quitar los pasos de prueba")
        }

        backToPanel()
        app.buttons["Inicio"].firstMatch.tap(); sleep(3)
        XCTAssertTrue(app.openPlace(named: XCUIApplication.testPlace), "Inicio no abrió Tienda Rosal")
        let llegar = app.staticTexts["Cómo llegar"].firstMatch
        XCTAssertTrue(scrollUntil(llegar, max: 12), "La página no muestra «Cómo llegar»")
        app.swipeUp(); sleep(1); shot("w3-inicio-pagina")
        XCTAssertTrue(app.staticTexts["Desde Terminal de buses"].firstMatch.exists, "Falta «Desde Terminal de buses»")
        for t in [s1, s2, "Mototaxi · 10 min · S/ 5 aprox.", "A pie · 5 min"] {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", t)).firstMatch.exists, "La página no muestra «\(t)»")
        }
        let y1 = app.staticTexts[s1].firstMatch.frame.minY, y2 = app.staticTexts[s2].firstMatch.frame.minY
        XCTAssertLessThan(y1, y2, "Los pasos no salen en orden")
    }

}

/// Compartir negocio (canvas «Compartir negocio · 1–3», 4 Dic 2026). Solo abre la hoja y el menú del
/// sistema; nunca envía nada.
final class CompartirUITests: XCTestCase {
    func test_compartirNegocio_hojaConOpciones_eHistoria() {
        let app = XCUIApplication(); app.launchArguments += ["-uiTesting"]; app.launch()
        XCTAssertTrue(app.openPlace(), "No se abrió Tienda Rosal")
        let share = app.buttons["Compartir"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 8)); share.tap()
        XCTAssertTrue(app.staticTexts["Compartir negocio"].waitForExistence(timeout: 5), "No abrió la hoja «Compartir negocio»")
        for b in ["Chat", "Historia", "Imagen", "Copiar", "Más"] { XCTAssertTrue(app.buttons[b].exists, "Falta «\(b)»") }
        XCTAssertTrue(app.textFields["Mensaje"].exists, "Falta el mensaje")
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "c1-hoja"; a.lifetime = .keepAlways; add(a)
        app.buttons["Copiar"].tap()
        XCTAssertTrue(app.buttons["Copiado"].waitForExistence(timeout: 3), "Copiar no confirma")
        app.buttons["Historia"].tap(); sleep(4)
        let b = XCTAttachment(screenshot: app.screenshot()); b.name = "c2-historia"; b.lifetime = .keepAlways; add(b)
    }

    /// Compartir producto: «Desde», «Lo vende», las 5 opciones (Keyla, 4 Dic 2026).
    func test_compartirProducto_hojaConPrecioYVendedor() {
        let app = XCUIApplication(); app.launchArguments += ["-uiTesting"]; app.launch()
        XCTAssertTrue(app.openPlace(), "No se abrió Tienda Rosal")
        let products = app.buttons.matching(NSPredicate(format: "label CONTAINS ', S/ '"))
        _ = products.firstMatch.waitForExistence(timeout: 10)
        app.swipeUp()
        guard let p = products.allElementsBoundByIndex.first(where: { $0.isHittable && $0.frame.maxY < app.frame.maxY - 170 }) else {
            return XCTFail("No hay producto para abrir")
        }
        p.tap()
        let share = app.buttons["Compartir"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 8)); share.tap()
        let title = app.staticTexts.matching(NSPredicate(format: "label IN {'Compartir producto', 'Compartir servicio'}")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), "No abrió «Compartir producto»")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Lo vende Tienda Rosal'")).firstMatch.exists, "Falta «Lo vende»")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'S/ '")).firstMatch.exists, "Falta el precio")
        for b in ["Chat", "Historia", "Imagen", "Copiar", "Más"] { XCTAssertTrue(app.buttons[b].exists, "Falta «\(b)»") }
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "p1-hoja-producto"; a.lifetime = .keepAlways; add(a)
    }

    /// Compartir publicación: sin «Imagen» y con el aviso de nombre (Keyla, 4 Dic 2026).
    func test_compartirPublicacion_hoja() {
        let app = XCUIApplication(); app.launchArguments += ["-uiTesting"]; app.launch()
        let tab = app.buttons["Comunidad"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 25)); tab.tap(); sleep(4)
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Publicación de'")).firstMatch
        guard let c = app.firstHittable(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Publicación de'")), timeout: 10) ?? (card.exists ? card : nil) else {
            let s = XCTAttachment(screenshot: app.screenshot()); s.name = "x-comunidad"; s.lifetime = .keepAlways; add(s)
            return XCTFail("No hay publicación en Comunidad")
        }
        c.tap(); sleep(3)
        guard let share = app.firstHittable(app.buttons.matching(NSPredicate(format: "label == 'Compartir'")), timeout: 8) else {
            let s = XCTAttachment(screenshot: app.screenshot()); s.name = "x-post"; s.lifetime = .keepAlways; add(s)
            return XCTFail("La publicación no tiene «Compartir»")
        }
        share.tap()
        XCTAssertTrue(app.staticTexts["Compartir publicación"].waitForExistence(timeout: 5), "No abrió «Compartir publicación»")
        XCTAssertFalse(app.buttons["Imagen"].exists, "La publicación no debe ofrecer «Imagen»")
        for b in ["Chat", "Historia", "Copiar", "Más"] { XCTAssertTrue(app.buttons[b].exists, "Falta «\(b)»") }
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "q1-hoja-publicacion"; a.lifetime = .keepAlways; add(a)
    }

}
