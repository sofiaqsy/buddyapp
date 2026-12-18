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

    /// Tarjeta «Transporte» de Inicio: el precio del grupo va debajo, sin repetir el mostrado.
    func test_groupLine_showsTheGroupPriceOnlyWhenItAddsSomething() {
        let one = pres("p", "por persona", 1), four = pres("g", "por grupo", 4)
        XCTAssertEqual(OfferUnits.groupLine([one, four], shown: one), "Grupo de 4: S/ 140")
        XCTAssertNil(OfferUnits.groupLine([four], shown: four))
        XCTAssertNil(OfferUnits.groupLine([one, pres("h", "por grupo", 4, visible: false)], shown: one))
        XCTAssertNil(OfferUnits.groupLine([one], shown: one))
    }

    func test_next14_areLimaDays_whateverThePhoneZone() {
        // 23:30 del 17 Dic en Lima = 04:30 del 18 Dic en UTC.
        let now = ISO8601DateFormatter().date(from: "2026-12-18T04:30:00Z")!
        let days = BookingRules.next14(from: now)
        XCTAssertEqual(days.count, 14)
        XCTAssertEqual(BookingRules.isoDay(days[0]), "2026-12-18")
        XCTAssertEqual(BookingRules.isoDay(days[13]), "2026-12-31")
    }

    func test_route_readsTheCitiesFromTheName() {
        XCTAssertEqual(TransportRoutes.route("Viaje Lima → Villa Rica")?.from, "Lima")
        XCTAssertEqual(TransportRoutes.route("Viaje Lima → Villa Rica")?.to, "Villa Rica")
        XCTAssertNil(TransportRoutes.route("Tour Pozuzo en auto"))
    }

    func test_mainRoute_dependsOnWhereThePersonIs() throws {
        let card = try JSONDecoder.buddy.decode(APIPlaceCardsResponse.self, from: Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "place_cards", withExtension: "json")))).items[0]
        func tile(_ name: String) -> LocalProductTile {
            let d = try! JSONSerialization.data(withJSONObject: ["id": name, "name": name])
            return LocalProductTile(id: name, card: card, product: try! JSONDecoder().decode(FincasProduct.self, from: d), pres: nil)
        }
        let all = [tile("Tour Villa Rica en auto"), tile("Viaje Villa Rica → Lima"), tile("Viaje Lima → Villa Rica")]
        XCTAssertEqual(TransportRoutes.main(all, inVillaRica: true)?.product.name, "Viaje Villa Rica → Lima")
        XCTAssertEqual(TransportRoutes.main(all, inVillaRica: false)?.product.name, "Viaje Lima → Villa Rica")
        XCTAssertNil(TransportRoutes.main([tile("Tour Villa Rica en auto")], inVillaRica: false))
    }

    func test_tourCard_shortNameAndCarPrice() {
        XCTAssertEqual(TransportCard.shortName("Tour Villa Rica en auto"), "Tour Villa Rica")
        XCTAssertEqual(TransportCard.shortName("Viaje Villa Rica → Lima"), "Viaje Villa Rica → Lima")
        let one = pres("p", "por persona", 1), four = pres("g", "por grupo", 4)
        XCTAssertEqual(OfferUnits.groupLine([one, four], shown: one, label: "Auto completo"), "Auto completo S/ 140")
    }

    func test_transportReserve_texts() {
        XCTAssertEqual(TransportReserve.title("Viaje Lima → Villa Rica"), "Lima → Villa Rica")
        XCTAssertEqual(TransportReserve.title("Tour Oxapampa en auto"), "Tour Oxapampa")
        XCTAssertEqual(TransportReserve.subtitle(product: "Viaje Lima → Villa Rica", business: "Mashin", seats: 4), "Con Mashin · auto para 4")
        XCTAssertEqual(TransportReserve.subtitle(product: "Tour Oxapampa en auto", business: "Mashin", seats: 4), "Con Mashin · salida desde Villa Rica")
        XCTAssertEqual(TransportReserve.periods.map(\.label), ["Mañana", "Tarde", "Noche"])
        XCTAssertEqual(TransportReserve.defaultPeriod(product: "Viaje Lima → Villa Rica"), "20:00")
        XCTAssertEqual(TransportReserve.defaultPeriod(product: "Tour Oxapampa en auto"), "08:00")
        XCTAssertEqual(TransportReserve.periodLabel("14:00"), "Tarde")
        XCTAssertEqual(TransportReserve.breakdown(people: 2, seats: true, unitPrice: 150, chargesOnce: false), "2 asientos × S/ 150")
        XCTAssertEqual(TransportReserve.breakdown(people: 3, seats: false, unitPrice: 75, chargesOnce: false), "3 personas × S/ 75")
        XCTAssertNil(TransportReserve.breakdown(people: 3, seats: false, unitPrice: 300, chargesOnce: true))
    }

    func test_transportForPlace_keepsOnlyTheTownTour() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "place_cards", withExtension: "json"))
        let card = try JSONDecoder.buddy.decode(APIPlaceCardsResponse.self, from: Data(contentsOf: url)).items[0]
        func offer(_ name: String) throws -> TransportOffer {
            let p = try JSONDecoder().decode(FincasProduct.self, from: JSONSerialization.data(withJSONObject:
                ["id": name, "name": name, "presentations": [["id": "a", "unit": "por persona", "price": 10, "packSize": 1]]]))
            return TransportOffer(card: card, product: p, pres: p.presentations![0])
        }
        let all = try ["Tour Oxapampa en auto", "Tour Villa Rica en auto", "Viaje Lima → Villa Rica", "Mototaxi"].map(offer)
        XCTAssertEqual(TransportReserve.forPlace(all, town: "Villa Rica").map(\.product.name), ["Tour Villa Rica en auto", "Mototaxi"])
        let others = try ["Tour Oxapampa en auto"].map(offer)
        XCTAssertEqual(TransportReserve.forPlace(others, town: "Villa Rica").count, 1, "nunca deja la lista vacía")
    }

    func test_transportCarPrice() throws {
        func pres(_ d: [String: Any]) throws -> FincasProduct.Presentation {
            try JSONDecoder().decode(FincasProduct.Presentation.self, from: JSONSerialization.data(withJSONObject: d))
        }
        let person = try pres(["id": "a", "unit": "por persona", "price": 35, "packSize": 1])
        let group = try pres(["id": "b", "unit": "por grupo", "price": 140, "packSize": 4])
        let person150 = try pres(["id": "c", "unit": "por persona", "price": 150, "packSize": 1])
        XCTAssertEqual(TransportReserve.carPrice([person, group], chosen: person, seats: 4), 140)
        XCTAssertEqual(TransportReserve.carPrice([person150], chosen: person150, seats: 4), 600, "sin precio de grupo: todos los asientos")
    }

    /// Un precio «por viaje» o «por grupo» ya es el del auto: no se multiplica por los asientos, y sin un
    /// precio por persona no hay nada que compartir (Keyla, 17 Dic 2026: el taxi de S/ 30 daba S/ 120).
    func test_transportTripPrice_isTheWholeCar() throws {
        func pres(_ d: [String: Any]) throws -> FincasProduct.Presentation {
            try JSONDecoder().decode(FincasProduct.Presentation.self, from: JSONSerialization.data(withJSONObject: d))
        }
        let trip = try pres(["id": "t", "unit": "por viaje", "price": 30, "packSize": 1])
        XCTAssertEqual(TransportReserve.carPrice([trip], chosen: trip, seats: 4), 30)
        XCTAssertEqual(TransportReserve.carPres([trip], chosen: trip)?.id, "t")
        XCTAssertNil(TransportReserve.sharePres([trip], chosen: trip), "solo por viaje: no se comparte")
        // Por persona y por viaje: compartir a S/ 30, el auto a S/ 100, desde cualquiera de los dos.
        let person = try pres(["id": "p", "unit": "por persona", "price": 30, "packSize": 1])
        let trip100 = try pres(["id": "v", "unit": "por viaje", "price": 100, "packSize": 1])
        XCTAssertEqual(TransportReserve.carPrice([person, trip100], chosen: person, seats: 4), 100)
        XCTAssertEqual(TransportReserve.sharePres([person, trip100], chosen: trip100)?.id, "p")
        XCTAssertEqual(TransportReserve.carPres([person, trip100], chosen: person)?.id, "v")
        // Solo por grupo: el auto, sin compartir. Un precio oculto no cuenta.
        let group = try pres(["id": "g", "unit": "por grupo", "price": 140, "packSize": 4])
        XCTAssertNil(TransportReserve.sharePres([group], chosen: group))
        let hidden = try pres(["id": "h", "unit": "por viaje", "price": 100, "packSize": 1, "visible": false])
        XCTAssertNil(TransportReserve.carPres([person, hidden], chosen: person))
    }

    func test_isTransport() {
        XCTAssertTrue(OfferUnits.isTransport("Transporte con conductor"))
        XCTAssertFalse(OfferUnits.isTransport("Guías"))
        XCTAssertFalse(OfferUnits.isTransport(nil))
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

/// Pestaña «Reservas», parte 1 (17 Dic 2026).
final class BookingRulesTests: XCTestCase {
    private func booking(_ id: String, _ status: String = "pending", date: String = "2026-12-19", time: String = "09:00",
                         people: Int = 1, product: String = "p1", created: String = "2026-12-17T10:00:00Z") -> BizBooking {
        BizBooking(id: id, conversationId: "c", productId: product, serviceName: "Tour", date: date, time: time,
                   people: people, total: 70, status: status, createdAt: created)
    }

    func test_propose_needsAChange_fromTheRequestAndTheLastProposal() {
        var b = booking("a")
        XCTAssertTrue(BookingRules.isUnchanged(day: "2026-12-19", time: "09:00", booking: b))
        XCTAssertFalse(BookingRules.isUnchanged(day: "2026-12-20", time: "09:00", booking: b))
        b.proposedDate = "2026-12-20"; b.proposedTime = "10:00"
        XCTAssertTrue(BookingRules.isUnchanged(day: "2026-12-20", time: "10:00", booking: b))
        XCTAssertFalse(BookingRules.isUnchanged(day: "2026-12-20", time: "11:00", booking: b))
    }

    func test_departures_groupSameServiceDayAndTime_inOrderOfArrival() {
        let all = [booking("b", people: 2, created: "2026-12-17T12:00:00Z"), booking("a"),
                   booking("later", time: "14:00"), booking("other", product: "p2")]
        let d = BookingRules.departures(all, .pending, today: "2026-12-17")
        XCTAssertEqual(d.map { $0.items.map(\.id) }, [["a", "b"], ["other"], ["later"]])
        XCTAssertEqual(d[0].people, 3)
    }

    func test_filters_confirmedStaysUntilTheDayEnds() {
        let today = "2026-12-19"
        XCTAssertEqual(BookingRules.filter(of: booking("1", "proposed"), today: today), .pending)
        XCTAssertEqual(BookingRules.filter(of: booking("2", "confirmed"), today: today), .confirmed)
        XCTAssertEqual(BookingRules.filter(of: booking("3", "confirmed"), today: "2026-12-20"), .past)
        XCTAssertEqual(BookingRules.filter(of: booking("4", "cancelled"), today: today), .past)
        XCTAssertEqual(BookingRules.filter(of: booking("5", "expired"), today: today), .past)
    }

    func test_badge_countsOnlyWhatTheBusinessMustAnswer() {
        XCTAssertEqual(BookingRules.toAnswer([booking("1"), booking("2", "proposed"), booking("3", "confirmed")]), 1)
    }

    func test_today_isPeruDay() {
        // 02:00 UTC del 18 sigue siendo el 17 en Perú.
        XCTAssertEqual(BookingRules.today(ISO8601DateFormatter().date(from: "2026-12-18T02:00:00Z")!), "2026-12-17")
    }

    func test_texts() {
        XCTAssertEqual(BookingRules.when("2026-12-19", "09:00"), "Sáb 19 dic, 9:00")
        XCTAssertEqual(BookingRules.dayText("2026-12-19"), "Sáb 19")
        XCTAssertEqual(BookingRules.month("2026-12-19"), "DICIEMBRE")
        XCTAssertEqual(BookingRules.isoTime(BookingRules.clock("09:05")!), "09:05")
    }

    func test_draft_sendsOnlyWhatItHas() {
        let d = BookingDraft(productId: "p", serviceName: "Tour", unit: nil, date: "2026-12-19", time: "09:00",
                             returnTime: nil, routeFrom: nil, routeTo: nil, people: 2, total: 70, note: nil).asDictionary
        XCTAssertNil(d["note"]); XCTAssertNil(d["returnTime"])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(d))
    }

    func test_thread_decodesWithAndWithoutBookings() throws {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        let old = try dec.decode(BizThread.self, from: Data(#"{"side":"traveler","messages":[]}"#.utf8))
        XCTAssertNil(old.bookings)
        let json = #"{"side":"business","messages":[],"bookings":[{"id":"b","conversationId":"c","messageId":"m","serviceName":"Tour","date":"2026-12-19","time":"09:00","returnTime":null,"people":2,"total":70,"status":"pending","expiresAt":"x","createdAt":"2026-12-17T10:00:00Z"}]}"#
        XCTAssertEqual(try dec.decode(BizThread.self, from: Data(json.utf8)).bookings?.first?.people, 2)
    }

    func test_oldChatRequest_isPastTheDayAfter() {
        let iso = { ISO8601DateFormatter().date(from: $0)! }
        let r = ReservaRequest(body: "Solicitud de reserva\nMashin\nFecha: Dom 6\nRecojo: 9:00")!
        XCTAssertFalse(r.isPast(sentAt: iso("2026-12-05T20:51:00Z"), now: iso("2026-12-06T23:00:00Z")))
        XCTAssertTrue(r.isPast(sentAt: iso("2026-12-05T20:51:00Z"), now: iso("2026-12-07T12:00:00Z")))
        // Pedida a fin de mes para el mes siguiente.
        XCTAssertFalse(r.isPast(sentAt: iso("2026-12-28T15:00:00Z"), now: iso("2026-12-30T15:00:00Z")))
        XCTAssertFalse(r.isPast(sentAt: nil))
        XCTAssertFalse(ReservaRequest(body: "Solicitud de reserva\nMashin\nFecha: pronto")!.isPast(sentAt: iso("2026-12-05T20:51:00Z"), now: iso("2027-12-05T20:51:00Z")))
    }

    func test_transportPrefersWholeCar_under200() {
        XCTAssertTrue(TransportReserve.prefersWholeCar(carPrice: 140))
        XCTAssertFalse(TransportReserve.prefersWholeCar(carPrice: 200))
        XCTAssertFalse(TransportReserve.prefersWholeCar(carPrice: 600))
        XCTAssertFalse(TransportReserve.prefersWholeCar(carPrice: 0))
    }
}
