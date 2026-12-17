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
}
