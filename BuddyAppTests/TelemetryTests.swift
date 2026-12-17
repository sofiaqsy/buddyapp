import XCTest
@testable import BuddyApp

/// La grabadora contra un servidor falso, con su propio archivo y sus propias
/// preferencias: nunca toca los datos reales de la app.
final class TelemetryTests: XCTestCase {
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var _status: Int? = 200, _bodies: [[String: Any]] = [], _headers: [[String: String]] = []
        var status: Int? { get { lock.withLock { _status } } set { lock.withLock { _status = newValue } } }
        var bodies: [[String: Any]] { lock.withLock { _bodies } }
        var headers: [[String: String]] { lock.withLock { _headers } }
        var events: [[String: Any]] { bodies.flatMap { $0["events"] as? [[String: Any]] ?? [] } }
        func reply(_ r: URLRequest) throws -> (Data, URLResponse) {
            lock.withLock {
                _bodies.append((try? JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: Any]) ?? [:])
                _headers.append(r.allHTTPHeaderFields ?? [:])
            }
            guard let status else { throw URLError(.notConnectedToInternet) }
            return (Data(), HTTPURLResponse(url: r.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
    private final class Clock: @unchecked Sendable { var t = Date() }

    private var file: URL!, suite: String!, defaults: UserDefaults!, server: Server!, clock: Clock!

    override func setUp() {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("t-\(UUID()).json")
        suite = "telemetry-\(UUID())"; defaults = UserDefaults(suiteName: suite)
        server = Server(); clock = Clock()
    }
    override func tearDown() { try? FileManager.default.removeItem(at: file); defaults.removePersistentDomain(forName: suite) }

    private func make() -> TelemetryRecorder {
        let s = server!, c = clock!
        return TelemetryRecorder(file: file, defaults: defaults, url: URL(string: "https://test.invalid/batch")!,
                                 now: { c.t }, send: { try s.reply($0) })
    }
    private let place = TelemetryEvent.placeOpened(id: "abc-1", .inicio, searchId: nil)
    private let photo = TelemetryEvent.photoFailed(.place, .network)

    func test_isOffInTheReleasedApp() {
        XCTAssertFalse(Telemetry.isOn, "Encenderla exige TELEMETRY_INGEST=on y los textos de privacidad")
    }

    func test_sendsTheContractAndNoIdentity() async throws {
        let r = make()
        await r.record(place, at: Date(timeIntervalSince1970: 1_797_000_000.12))
        await r.flush()
        let e = try XCTUnwrap(server.events.first)
        XCTAssertEqual(Set(e.keys), ["v", "event_id", "event", "category", "kind", "ts", "session_id", "install_id", "platform",
                                     "app_version", "os_version", "device_class", "network", "screen", "props"])
        XCTAssertEqual(e["event"] as? String, "place_opened"); XCTAssertEqual(e["category"] as? String, "analytics")
        XCTAssertNotNil((e["ts"] as? String)?.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{1,3}Z$"#, options: .regularExpression))
        XCTAssertEqual(server.bodies.first?["analytics_enabled"] as? Bool, true)
        XCTAssertNil(server.headers.first?["Authorization"], "los eventos viajan sin sesión")
        let left = await r.queue.count; XCTAssertEqual(left, 0)
    }

    func test_offline_keepsEventsAndRetriesWithTheSameId() async {
        server.status = nil
        let r = make()
        await r.record(photo, at: Date()); await r.flush()
        await r.flush()
        XCTAssertEqual(server.bodies.count, 1, "tras un fallo espera antes de insistir")
        server.status = 200
        clock.t = clock.t.addingTimeInterval(31)
        await r.flush()
        let ids = server.events.compactMap { $0["event_id"] as? String }
        XCTAssertEqual(ids.count, 2); XCTAssertEqual(Set(ids).count, 1)
        let left = await r.queue.count; XCTAssertEqual(left, 0)
    }

    func test_survivesClosingTheApp() async {
        server.status = nil
        let a = make(); await a.record(photo, at: Date()); await a.flush()
        let before = await a.queue, after = await make().queue
        XCTAssertEqual(after, before); XCTAssertEqual(after.count, 1)
    }

    func test_brokenFile_startsEmpty() async {
        try? Data("{roto".utf8).write(to: file)
        let n = await make().queue.count; XCTAssertEqual(n, 0)
    }

    func test_optOut_dropsUsageAndKeepsErrors() async {
        let r = make()
        await r.record(place, at: Date()); await r.record(photo, at: Date())
        defaults.set(true, forKey: Telemetry.optOutKey)
        await r.analyticsChanged()
        await r.record(place, at: Date())
        let names = await r.queue.map(\.event); XCTAssertEqual(names, ["photo_failed"])
        await r.flush()
        XCTAssertEqual(server.bodies.first?["analytics_enabled"] as? Bool, false)
    }

    func test_fullQueue_dropsOldestUsageFirst() async {
        server.status = nil
        let r = make()
        await r.record(photo, at: Date())
        for _ in 0..<TelemetryRecorder.maxEvents { await r.record(place, at: Date()) }
        let q = await r.queue
        XCTAssertEqual(q.count, TelemetryRecorder.maxEvents); XCTAssertEqual(q.first?.event, "photo_failed")
    }

    func test_groupsOfFifty_andSendsAtForty() async {
        server.status = nil
        let r = make()
        for _ in 0..<39 { await r.record(photo, at: Date()) }
        XCTAssertEqual(server.bodies.count, 0)
        for _ in 0..<81 { await r.record(photo, at: Date()) }
        server.status = 200
        let before = server.bodies.count
        await r.flush(force: true)
        XCTAssertEqual(server.bodies.dropFirst(before).map { ($0["events"] as? [Any])?.count }, [50, 50, 20])
    }

    func test_serverOff_keeps_andRejectedGroupIsNotRepeatedForever() async {
        server.status = 404
        let r = make(); await r.record(photo, at: Date()); await r.flush()
        var left = await r.queue.count; XCTAssertEqual(left, 1)
        server.status = 400; await r.flush(force: true)
        left = await r.queue.count; XCTAssertEqual(left, 0)
    }

    func test_accountDeleted_newIdentifier() async {
        server.status = nil
        let r = make()
        await r.record(photo, at: Date()); let a = await r.queue.first?.install_id
        await r.forget(); let n = await r.queue.count; XCTAssertEqual(n, 0)
        await r.record(photo, at: Date()); let b = await r.queue.first?.install_id
        XCTAssertNotEqual(a, b)
    }

    func test_signalBack_recordsTimeAndSends() async {
        let r = make(), t = Date()
        await r.networkChanged(to: "offline", at: t)
        XCTAssertEqual(server.bodies.count, 0)
        await r.networkChanged(to: "wifi", at: t.addingTimeInterval(5))
        XCTAssertEqual((server.events.last?["props"] as? [String: Any])?["offline_ms"] as? Int, 5000)
    }

    func test_strangeId_isNotRecorded() async {
        let r = make(); await r.record(.placeOpened(id: "google:a b", .search, searchId: nil), at: Date())
        let n = await r.queue.count; XCTAssertEqual(n, 0)
    }

    func test_route_hasNoIdsOrData() {
        XCTAssertEqual(TelemetryEvent.route("/places/3F2B8C1A-1111-4222-8333-444455556666/context?lat=-10.7"), "/v1/places/:id/context")
        XCTAssertEqual(TelemetryEvent.route("/places/nearby?lat=1"), "/v1/places/nearby")
        XCTAssertEqual(TelemetryEvent.route("/x/María López"), "/v1/x/:id")
    }

    func test_whatCountsAsFailure() {
        XCTAssertNil(Telemetry.failure(URLError(.cancelled))); XCTAssertNil(Telemetry.failure(CancellationError()))
        XCTAssertEqual(Telemetry.failure(URLError(.timedOut)), .timeout)
        XCTAssertEqual(Telemetry.failure(URLError(.notConnectedToInternet)), .offline)
        XCTAssertTrue(Telemetry.isFailure(500)); XCTAssertFalse(Telemetry.isFailure(401)); XCTAssertFalse(Telemetry.isFailure(200))
    }

    // MARK: Ubicación

    func test_point_leavesTheAddress() {
        let a = PrivatePoint.split("/home/bootstrap?lat=-10.73514&lng=-75.2676&radius_km=15")
        XCTAssertEqual(a.path, "/home/bootstrap?radius_km=15"); XCTAssertEqual(a.point, "-10.73514,-75.2676")
        XCTAssertEqual(PrivatePoint.split("/statuses?lat=-10.7&lng=-75.2").path, "/statuses")
        for same in ["/places", "/places?q=lat", "/places/in-bounds?min_lat=1&min_lng=2", "/x?lat=1", "/x?lat=a&lng=2"] {
            let r = PrivatePoint.split(same); XCTAssertEqual(r.path, same); XCTAssertNil(r.point)
        }
    }

    func test_request_carriesThePointInAHeader() async throws {
        let original = APIClient.session
        defer { APIClient.session = original; StubURLProtocol.reset() }
        StubURLProtocol.reset(); APIClient.session = StubURLProtocol.session()
        StubURLProtocol.handler = { _ in .init(status: 200, body: Data(#"{"spots":[]}"#.utf8)) }
        _ = try await APIClient.shared.fetchNearbySpots(lat: -10.73514, lng: -75.2676, radius: 4321)
        let r = try XCTUnwrap(StubURLProtocol.requests.first { $0.url?.query?.contains("radius=4321") == true })
        XCTAssertEqual(r.value(forHTTPHeaderField: "X-Buddy-Point"), "-10.73514,-75.2676")
        XCTAssertFalse(r.url!.absoluteString.contains("10.73"))
    }

    // MARK: Tiempo por pantalla y funciones

    @MainActor private func screens() -> (ScreenTime, () -> [TelemetryEvent]) {
        final class Box { var e: [TelemetryEvent] = [] }
        let box = Box(), c = clock!
        let s = ScreenTime(now: { c.t }, emit: { box.e.append($0) })
        s.start()
        return (s, { box.e })
    }
    private func wait(_ s: Double) { clock.t = clock.t.addingTimeInterval(s) }

    @MainActor func test_screenTime_openAndGoBack() {
        let (s, events) = screens(), place = UUID()
        wait(5); s.tap(at: .zero); s.enter(place, .place)
        wait(8); s.leave(place)
        wait(2); s.select(tab: 3, screen: .yo)
        XCTAssertEqual(events(), [.screenViewed(.inicio, ms: 5000, taps: 1, .forward), .screenViewed(.place, ms: 8000, taps: 0, .back),
                                  .screenViewed(.inicio, ms: 2000, taps: 0, .tab)])
    }

    /// En una pila, al volver iOS muestra la de atrás ANTES de quitar la de adelante.
    @MainActor func test_screenTime_backInsideAStack() {
        let (s, events) = screens(), a = UUID(), b = UUID()
        wait(1); s.enter(a, .place); wait(1); s.enter(b, .chat); s.leave(a)
        wait(4); s.enter(a, .place); s.leave(b)
        XCTAssertEqual(events().last, .screenViewed(.chat, ms: 4000, taps: 0, .back))
        XCTAssertEqual(events().count, 3)
    }

    @MainActor func test_screenTime_backgroundDoesNotCount() {
        let (s, events) = screens()
        wait(3); XCTAssertEqual(s.pause(), .screenViewed(.inicio, ms: 3000, taps: 0, .background))
        wait(3600); s.start(); wait(2); s.select(tab: 1, screen: .community)
        XCTAssertEqual(events(), [.screenViewed(.inicio, ms: 2000, taps: 0, .tab)])
    }

    /// Un detalle abierto en Inicio no se queda con el tiempo de otra pestaña.
    @MainActor func test_screenTime_detailBelongsToItsTab() {
        let (s, events) = screens()
        s.enter(UUID(), .place); wait(1); s.select(tab: 2, screen: .conexiones); wait(6); s.select(tab: 0, screen: .inicio)
        XCTAssertEqual(events().last, .screenViewed(.conexiones, ms: 6000, taps: 0, .tab))
    }

    @MainActor func test_rapidTaps_onlySameSpotAndNotSteppers() {
        let (s, events) = screens()
        for i in 0..<4 { s.tap(at: CGPoint(x: i * 100, y: 0)); wait(0.2) }
        for _ in 0..<4 { s.tap(at: .zero); wait(1) }
        for _ in 0..<6 { s.tap(at: .zero); s.stepperTap(); wait(0.2) }
        XCTAssertEqual(events(), [])
        wait(2)
        for _ in 0..<6 { s.tap(at: .zero); wait(0.2) }
        XCTAssertEqual(events(), [.rapidTaps(.inicio)], "un solo aviso por enredo")
        s.enter(UUID(), .map)
        for _ in 0..<6 { s.tap(at: .zero); wait(0.2) }
        XCTAssertEqual(events().filter { $0 == .rapidTaps(.map) }.count, 0)
    }

    func test_feature_fromRequest() {
        let id = "3F2B8C1A-1111-4222-8333-444455556666"
        XCTAssertEqual(TelemetryEvent.Feature.from("PUT", "/integrations/fincas/spots/\(id)/save"), .savePlace)
        XCTAssertNil(TelemetryEvent.Feature.from("DELETE", "/integrations/fincas/spots/\(id)/save"), "quitar no es usar")
        XCTAssertEqual(TelemetryEvent.Feature.from("PUT", "/trips/\(id)/like"), .likePost)
        XCTAssertEqual(TelemetryEvent.Feature.from("POST", "/integrations/business-chat/\(id)/messages"), .chatBusiness)
        XCTAssertEqual(TelemetryEvent.Feature.from("POST", "/messages/\(id)"), .chatPerson)
        XCTAssertNil(TelemetryEvent.Feature.from("PATCH", "/messages/\(id)/read"))
        XCTAssertEqual(TelemetryEvent.Feature.from("PUT", "/integrations/fincas/spots/\(id)/how-to-get"), .editBusiness)
        XCTAssertNil(TelemetryEvent.Feature.from("GET", "/places/\(id)"))
    }

    func test_errorSaysWhichScreen() async {
        let r = make(); await r.record(photo, at: Date(), screen: .product)
        let s = await r.queue.first?.screen; XCTAssertEqual(s, "product")
    }

    /// La lista de la app y la del servidor tienen que ser la misma (solo en la Mac de Keyla).
    func test_contract_hasEveryScreenAndFeature() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../.claude/skills/observability/event-schema.json").standardizedFileURL
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { throw XCTSkip("sin el contrato") }
        for v in TelemetryEvent.Screen.allCases.map(\.rawValue) + TelemetryEvent.Feature.allCases.map(\.rawValue) {
            XCTAssertTrue(text.contains("\"\(v)\""), v)
        }
    }

    /// Lo guardado con @AppStorage en versiones anteriores se sigue leyendo.
    @MainActor func test_savedSetting_readsWhatWasSaved() {
        let key = "test.savedSetting"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        XCTAssertFalse(SavedSetting(wrappedValue: false, key).wrappedValue)
        SavedSetting(wrappedValue: false, key).wrappedValue = true
        XCTAssertTrue(UserDefaults.standard.bool(forKey: key))
        XCTAssertTrue(SavedSetting(wrappedValue: false, key).wrappedValue)
    }
}
