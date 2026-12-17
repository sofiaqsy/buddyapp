import XCTest
@testable import BuddyApp

/// «Quitar negocio» se mantiene en el servidor (buddy-core, 4 Dic 2026): un negocio quitado
/// solo vuelve si la app lo pide en restoreFarmIds al agregarlo a propósito («Vincular» o el
/// enlace de invitación). La sincronización nunca lo pide. Pruebas puras: sin red ni UserDefaults.
final class BusinessReaddTests: XCTestCase {
    private func biz(_ farm: String?, _ name: String) -> FincasAuth.Business {
        FincasAuth.Business(businessId: "b-\(name)", farmId: farm, name: name, role: "owner")
    }

    func test_removedAmong_onlyRemovedOnesWithoutRepeats() {
        XCTAssertEqual(AccountStore.removedAmong(["f1", "f2", "f1", "f3"], removed: ["f1", "f3", "f9"]), ["f1", "f3"])
        XCTAssertEqual(AccountStore.removedAmong(["f1", "f2"], removed: []), [])
    }

    func test_removedNamed_matchesNameWithoutCaseOrAccents() {
        let list = [biz("f1", "Café Mashin"), biz("f2", "Lunayesitos"), biz(nil, "Café Mashin")]
        XCTAssertEqual(AccountStore.removedNamed("cafe mashin", in: list, removed: ["f1", "f2"]), ["f1"])
        XCTAssertEqual(AccountStore.removedNamed("Café Mashin", in: list, removed: ["f2"]), [])
        XCTAssertEqual(AccountStore.removedNamed("Otro", in: list, removed: ["f1", "f2"]), [])
    }

    func test_linkBody_sendsRestoreFarmIdsOnlyWhenThereAreSome() {
        let sync = APIClient.fincasLinkBody(firebaseToken: "t", restoreFarmIds: [])
        XCTAssertEqual(sync["firebaseToken"] as? String, "t")
        XCTAssertNil(sync["restoreFarmIds"])
        let readd = APIClient.fincasLinkBody(firebaseToken: "t", restoreFarmIds: ["f1"])
        XCTAssertEqual(readd["restoreFarmIds"] as? [String], ["f1"])
    }
}

/// «Crear negocio» (Android BusinessRequestLogicTest, 15 Dic 2026): Apartalo acepta una solicitud
/// abierta por persona, y la categoría elegida se busca por su nombre en el catálogo. Sin red.
final class BusinessRequestLogicTests: XCTestCase {
    private typealias R = BusinessRequestLogic

    private func open(_ json: String) throws -> [String]? {
        R.openRequests(try JSONDecoder().decode(FincasAuth.SessionAnswer.self, from: Data(json.utf8)))
    }

    /// Las respuestas reales de POST /api/auth/session de Apartalo.
    func test_openRequests_readsEachSessionStatus() throws {
        XCTAssertEqual(try open(#"{"status":"business_pending","businessName":"Café Luis"}"#), ["Café Luis"])
        XCTAssertEqual(try open(#"{"status":"business_pending"}"#), [])
        XCTAssertEqual(try open(#"""
            {"status":"active","businesses":[{"businessId":"b1","farmId":"f1","name":"Finca Rosal","role":"owner"}],
             "pending":[{"kind":"join","businessName":"Mashin"},{"kind":"business","businessName":"Café Luis"}]}
            """#), ["Café Luis"])
        XCTAssertEqual(try open(#"{"status":"active","businesses":[],"pending":[]}"#), [])
        XCTAssertEqual(try open(#"{"status":"no_invitation"}"#), [])
        // No dicen nada de las solicitudes.
        XCTAssertNil(try open(#"{"status":"active","businesses":[]}"#))
        XCTAssertNil(try open(#"{"status":"join_pending","businessName":"Mashin"}"#))
    }

    func test_submit_sendsWhenNothingIsOpen() async throws {
        var sent = 0
        try await R.submit(name: "Café Luis", openRequests: { [] }, send: { sent += 1 })
        try await R.submit(name: "Café Luis", openRequests: { nil }, send: { sent += 1 })
        XCTAssertEqual(sent, 2)
    }

    /// Ya había llegado (se cortó la señal al enviarlo): no se manda otra vez y no es un error.
    func test_submit_sameNameAlreadyOpen_countsAsSent() async throws {
        var sent = 0
        try await R.submit(name: " cafe luis ", openRequests: { ["Café Luis"] }, send: { sent += 1 })
        XCTAssertEqual(sent, 0)
    }

    func test_submit_anotherOneOpen_tellsThePersonAndSendsNothing() async {
        var sent = 0
        do {
            try await R.submit(name: "Finca Sol", openRequests: { ["Café Luis"] }, send: { sent += 1 })
            XCTFail("debía avisar")
        } catch {
            XCTAssertEqual(error.localizedDescription,
                           "Café Luis todavía está en revisión. Cuando lo aprobemos podrás crear otro negocio.")
        }
        XCTAssertEqual(sent, 0)
    }

    /// Si no se pudo mirar (sin señal), no se manda a ciegas.
    func test_submit_checkFails_sendsNothing() async {
        var sent = 0
        do {
            try await R.submit(name: "Finca Sol", openRequests: { throw URLError(.notConnectedToInternet) }, send: { sent += 1 })
            XCTFail("debía fallar")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        }
        XCTAssertEqual(sent, 0)
    }

    /// Las categorías de negocio del catálogo (026_catalog_v1.sql; «Artesanía y cultura Yanesha» pasó a
    /// «Artesanía y cultura» el 26 Nov 2026): cada opción de «¿Qué ofreces?» tiene la suya.
    func test_categoryId_everyOptionMatchesTheCatalog() {
        let names = ["Fincas", "Tostadurías", "Cafeterías", "Industria y maquinaria", "Centros recreativos y jardines",
                     "Restaurantes y comida local", "Hospedaje", "Productos locales", "Artesanía y cultura",
                     "Guías y actividades", "Transporte con conductor", "Alquiler de vehículos"]
        let catalog = names.map { APISpotCategory(id: $0, name: $0, icon: nil) }
        for option in AddBusinessFlow.categories {
            XCTAssertEqual(R.categoryId(for: option, in: catalog), option)
        }
        XCTAssertEqual(R.categoryId(for: "cafeterias", in: catalog), "Cafeterías")
        XCTAssertNil(R.categoryId(for: "Eventos", in: catalog))
        XCTAssertNil(R.categoryId(for: " ", in: catalog))
    }
}
