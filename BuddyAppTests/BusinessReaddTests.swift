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
