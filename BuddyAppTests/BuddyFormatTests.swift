import XCTest
@testable import BuddyApp

/// Formatos compartidos: textos exactos con fechas fijas (nunca Date()).
final class BuddyFormatTests: XCTestCase {
    private let lima = TimeZone(identifier: "America/Lima")!
    /// 2026-12-02 14:05:00 en Lima (UTC-5) → 19:05 UTC.
    private var fixed: Date { Date(timeIntervalSince1970: 1_796_238_300) }

    private func s(_ f: DateFormatter) -> String {
        let old = f.timeZone; f.timeZone = lima; defer { f.timeZone = old }
        return f.string(from: fixed)
    }

    func test_dateFormats_esPE() {
        XCTAssertEqual(s(BuddyFormat.monthYear), "diciembre 2026")
        XCTAssertEqual(s(BuddyFormat.dayShortMonth), "2 dic.")
        XCTAssertEqual(s(BuddyFormat.dayDeMonth), "2 de diciembre")
        XCTAssertEqual(s(BuddyFormat.weekdayDotDayDeMonth), "miércoles · 2 de diciembre")
        XCTAssertEqual(s(BuddyFormat.weekdayCommaDayDeMonth), "miércoles, 2 de diciembre")
        XCTAssertEqual(s(BuddyFormat.weekday), "miércoles")
        XCTAssertEqual(s(BuddyFormat.hourMinuteES), "14:05")
        XCTAssertEqual(s(BuddyFormat.hourMinute), "14:05")
    }

    func test_parseISO_withAndWithoutFraction() {
        XCTAssertEqual(BuddyFormat.parseISO("2026-12-02T19:05:00.000Z"), fixed)
        XCTAssertEqual(BuddyFormat.parseISO("2026-12-02T19:05:00Z"), fixed)
        XCTAssertNil(BuddyFormat.parseISO("no es fecha"))
    }

    func test_timeAgo() {
        XCTAssertEqual(BuddyFormat.timeAgo(nil, now: fixed), "recién")
        XCTAssertEqual(BuddyFormat.timeAgo(fixed.addingTimeInterval(-30), now: fixed), "hace un momento")
        XCTAssertEqual(BuddyFormat.timeAgo(fixed.addingTimeInterval(-300), now: fixed), "hace 5 min")
        XCTAssertEqual(BuddyFormat.timeAgo(fixed.addingTimeInterval(-7200), now: fixed), "hace 2 h")
        XCTAssertEqual(BuddyFormat.timeAgo(fixed.addingTimeInterval(-3 * 86400), now: fixed), "hace 3 d")
    }

    func test_arrival() {
        XCTAssertEqual(BuddyFormat.arrival(fixed.addingTimeInterval(60), now: fixed), "Llega hoy")
        XCTAssertEqual(BuddyFormat.arrival(fixed.addingTimeInterval(86400 + 60), now: fixed), "Llega mañana")
        XCTAssertEqual(BuddyFormat.arrival(fixed.addingTimeInterval(3 * 86400 + 60), now: fixed), "En 3 días")
    }

    func test_price() {
        XCTAssertEqual(BuddyFormat.price(25.9), "S/ 25.90")
        XCTAssertEqual(BuddyFormat.price(20), "S/ 20.00")
        XCTAssertEqual(BuddyFormat.priceShort(20), "S/ 20")
        XCTAssertEqual(BuddyFormat.priceShort(25.9), "S/ 25.90")
    }

    /// Precio y tamaño: solo números, un separador decimal (2 Dic 2026).
    func testDecimalInputKeepsOnlyNumbers() {
        XCTAssertEqual(DecimalInput.clean("de prueba1"), "1")
        XCTAssertEqual(DecimalInput.clean("12,50"), "12.50")
        XCTAssertEqual(DecimalInput.clean("1.2.3"), "1.23")
        XCTAssertEqual(DecimalInput.clean("S/ 35.00"), "35.00")
        XCTAssertEqual(DecimalInput.clean(""), "")
    }

    /// «Siguiente: agrega tu WhatsApp», no «whatsapp».
    func testChecklistLabelKeepsBrandCase() {
        XCTAssertEqual(BusinessProfileEditor.sentenceCase("Agrega tu WhatsApp"), "agrega tu WhatsApp")
        XCTAssertEqual(BusinessProfileEditor.sentenceCase(""), "")
    }
}
