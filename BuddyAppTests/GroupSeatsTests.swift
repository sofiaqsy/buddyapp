import XCTest
@testable import BuddyApp

/// Asientos de tours (Keyla, 12 Dic 2026): un precio «por grupo» con tamaño N
/// limita la reserva a N personas. Pruebas puras: sin red.
final class GroupSeatsTests: XCTestCase {
    private func pres(_ id: String, _ unit: String, _ size: Double?, visible: Bool? = true) -> FincasProduct.Presentation {
        FincasProduct.Presentation(id: id, packSize: size, unit: unit, price: 140, stock: nil, visible: visible, photos: nil)
    }

    func test_groupSeats_onlyForGroupsBiggerThanOne() {
        XCTAssertEqual(OfferUnits.groupSeats(pres("a", "por grupo", 4)), 4)
        XCTAssertNil(OfferUnits.groupSeats(pres("b", "por grupo", 1)))
        XCTAssertNil(OfferUnits.groupSeats(pres("c", "por grupo", nil)))
        XCTAssertNil(OfferUnits.groupSeats(pres("d", "por persona", 4)))
    }

    func test_maxPeople_groupPriceStopsAtItsSeats() {
        let g = pres("g", "por grupo", 4)
        XCTAssertEqual(OfferUnits.maxPeople(for: g, in: [g]), 4)
    }

    func test_maxPeople_perPersonUsesBiggestVisibleGroup() {
        let p = pres("p", "por persona", 1)
        let all = [p, pres("g4", "por grupo", 4), pres("g6", "por grupo", 6), pres("g9", "por grupo", 9, visible: false)]
        XCTAssertEqual(OfferUnits.maxPeople(for: p, in: all), 6)
    }

    func test_maxPeople_withoutGroupsIsFifty() {
        let p = pres("p", "por persona", 1)
        XCTAssertEqual(OfferUnits.maxPeople(for: p, in: [p]), 50)
    }

    func test_label_showsSeats() {
        XCTAssertEqual(pres("g", "por grupo", 4).label, "por grupo de 4")
        XCTAssertEqual(pres("g", "por grupo", 1).label, "por grupo")
    }

    // Elegir entre «por persona» y «por grupo» (Keyla, 17 Dic 2026).

    func test_savedSize_groupKeepsItsSeats() {
        XCTAssertEqual(OfferUnits.savedSize(unit: "por grupo", typed: 4), 4)
        XCTAssertNil(OfferUnits.savedSize(unit: "por grupo", typed: nil))
        XCTAssertNil(OfferUnits.savedSize(unit: "por grupo", typed: 0))
        XCTAssertNil(OfferUnits.savedSize(unit: "por grupo", typed: 2.5))
    }

    func test_savedSize_otherServicesAreOne_productsKeepTheirAmount() {
        XCTAssertEqual(OfferUnits.savedSize(unit: "por persona", typed: nil), 1)
        XCTAssertEqual(OfferUnits.savedSize(unit: "g", typed: 250), 250)
        XCTAssertNil(OfferUnits.savedSize(unit: "g", typed: 0))
    }

    func test_chargesOnce_onlyGroupAndTrip() {
        XCTAssertTrue(OfferUnits.chargesOnce("por grupo"))
        XCTAssertTrue(OfferUnits.chargesOnce("por viaje"))
        XCTAssertFalse(OfferUnits.chargesOnce("por persona"))
        XCTAssertFalse(OfferUnits.chargesOnce(nil))
    }

    func test_choiceTitle_transportAsksHowToGo() {
        XCTAssertEqual(OfferUnits.choiceTitle(category: "Transporte con conductor"), "¿Cómo quieres ir?")
        XCTAssertEqual(OfferUnits.choiceTitle(category: "Hospedaje"), "Elige una opción")
        XCTAssertEqual(OfferUnits.choiceTitle(category: nil), "Elige una opción")
    }

    // «Por persona» y «por grupo» no son presentaciones: el servicio sale una vez.

    private func priced(_ id: String, _ unit: String, _ size: Double, _ price: Double, visible: Bool = true) -> FincasProduct.Presentation {
        FincasProduct.Presentation(id: id, packSize: size, unit: unit, price: price, stock: nil, visible: visible, photos: nil)
    }

    func test_listed_serviceAppearsOnceWithLowestPrice() {
        let all = [priced("g", "por grupo", 4, 280), priced("p", "por persona", 1, 70)]
        XCTAssertEqual(OfferUnits.listed(all).map(\.id), ["p"])
    }

    func test_listed_hiddenPriceNeverChosen() {
        let all = [priced("p", "por persona", 1, 70, visible: false), priced("g", "por grupo", 4, 280)]
        XCTAssertEqual(OfferUnits.listed(all).map(\.id), ["g"])
    }

    func test_listed_productsKeepEachPresentation() {
        let all = [priced("a", "g", 250, 25), priced("b", "g", 500, 45)]
        XCTAssertEqual(OfferUnits.listed(all).map(\.id), ["a", "b"])
    }
}
