import XCTest
@testable import BuddyApp

/// Visor de publicaciones seguidas (Keyla, 21 Nov 2026): al deslizar después
/// de la última foto se pasa a la siguiente publicación.
final class StoryPagesTests: XCTestCase {
    private func pages(_ counts: [Int]) -> [StoryViewerSheet.Page] {
        StoryPages.make(counts: counts) { j, p in "j\(j)p\(p)" }
    }

    func test_photosOfAllPublicationsInOrder() {
        let r = pages([2, 3])
        XCTAssertEqual(r.map(\.url), ["j0p0", "j0p1", "j1p0", "j1p1", "j1p2"])
        // La foto que sigue a la última de la primera es la primera de la segunda.
        XCTAssertEqual(r[2].j, 1); XCTAssertEqual(r[2].p, 0)
    }

    func test_publicationWithoutPhotosStillHasOnePage() {
        let r = pages([1, 0, 2])
        XCTAssertEqual(r.count, 4)
        XCTAssertEqual(r[1].j, 1)
    }

    func test_singlePublication_unchanged() {
        XCTAssertEqual(pages([3]).map(\.p), [0, 1, 2])
    }

    func test_openAtTappedPublication_firstPhoto() {
        let r = pages([2, 3, 1])
        XCTAssertEqual(r.firstIndex { $0.j == 1 }, 2)
        XCTAssertEqual(r.firstIndex { $0.j == 2 }, 5)
    }
}

/// Publicación sin repetir el destino (Keyla, 2 Dic 2026: "Villa Rica" salía 3 veces).
final class PublicationTextTests: XCTestCase {
    func test_caption_titleEqualsDestination_isDropped() {
        XCTAssertEqual(PublicationText.caption(title: "Villa Rica", description: "Holi", place: "Villa Rica"), "Holi")
    }
    func test_caption_titleEqualsDestination_ignoresCaseAndAccents() {
        XCTAssertEqual(PublicationText.caption(title: " villa rica ", description: nil, place: "Villa Rica"), "")
        XCTAssertEqual(PublicationText.caption(title: "Peru", description: "Viaje", place: "Perú"), "Viaje")
    }
    func test_caption_otherTitle_isKept() {
        XCTAssertEqual(PublicationText.caption(title: "Expo café Perú", description: nil, place: "Lima"), "Expo café Perú")
        XCTAssertEqual(PublicationText.caption(title: "Mercado de Villa Rica", description: "Rico", place: "Villa Rica"), "Mercado de Villa Rica. Rico")
    }
    func test_placeChip_sameAsDestination_isHidden() {
        XCTAssertNil(PublicationText.placeChip(spot: "Villa Rica", place: "Villa Rica"))
        XCTAssertNil(PublicationText.placeChip(spot: nil, place: "Villa Rica"))
        XCTAssertNil(PublicationText.placeChip(spot: "  ", place: "Villa Rica"))
    }
    func test_placeChip_moreSpecificPlace_isShown() {
        XCTAssertEqual(PublicationText.placeChip(spot: "Mercado de Villa Rica", place: "Villa Rica"), "Mercado de Villa Rica")
    }
}
