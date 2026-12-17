import UIKit
import SwiftUI
import Network
import os

// MARK: – Grabadora de eventos propia (Keyla, dic 2026)
//
// Regla principal: la app nunca espera por esto. `track` solo apunta el evento
// y vuelve; guardar y enviar ocurre fuera del hilo principal. Sin temporizador:
// se envía al salir de la app, al volver la señal o cuando hay 40 eventos.
enum Telemetry {
    /// APAGADA. Encenderla (true) exige antes: TELEMETRY_INGEST=on en buddy-core
    /// y los textos de privacidad de la App Store y del manifiesto al día.
    private static let enabledInThisVersion = false

    /// Solo en Debug: `-BuddyTelemetryURL http://…` la enciende contra un servidor de prueba.
    private static let testURL: URL? = {
        #if DEBUG
        return UserDefaults.standard.string(forKey: "BuddyTelemetryURL").flatMap(URL.init(string:))
        #else
        return nil
        #endif
    }()

    static let isOn = enabledInThisVersion || testURL != nil

    static let shared: TelemetryRecorder = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return TelemetryRecorder(
            file: dir.appendingPathComponent("buddy_events.json"), defaults: .standard,
            url: testURL ?? URL(string: APIClient.shared.baseURL + "/telemetry/batch")!,
            send: { try await APIClient.session.data(for: $0) })
    }()

    static func track(_ event: @autoclosure () -> TelemetryEvent) {
        guard isOn else { return }
        let e = event(), now = Date(), screen = currentScreen
        Task.detached(priority: .utility) { await shared.record(e, at: now, screen: screen) }
    }

    /// La pantalla que se ve: así un error también dice dónde pasó.
    static var currentScreen: TelemetryEvent.Screen? {
        get { screenBox.withLock { $0 } }
        set { screenBox.withLock { $0 = newValue } }
    }
    private static let screenBox = OSAllocatedUnfairLock<TelemetryEvent.Screen?>(initialState: nil)

    /// Una función terminó bien o mal. Las peticiones normales se cuentan solas (ver `watching`).
    static func used(_ f: TelemetryEvent.Feature, ok: Bool = true) { track(.featureUsed(f, ok: ok)) }

    /// Se llama una vez, al mostrarse la primera pantalla.
    @MainActor static func start() {
        guard isOn, !started else { return }
        started = true
        // iOS puede abrir la app en segundo plano: eso no es un arranque real.
        let ms = Cronometro.desdeArranque()
        if ms < 60_000 { track(.appStarted(cold: true, ms: ms)) }
        ScreenTime.shared.start()
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            let left = Date()
            leftAt = left
            let last = MainActor.assumeIsolated { ScreenTime.shared.pause() }
            var id = UIBackgroundTaskIdentifier.invalid
            let finish = { @MainActor in
                if id != .invalid { UIApplication.shared.endBackgroundTask(id); id = .invalid }
            }
            id = UIApplication.shared.beginBackgroundTask { Task { @MainActor in finish() } }
            Task {
                if let last { await shared.record(last, at: left) }
                await shared.flush(force: true); await finish()
            }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            if let leftAt, Date().timeIntervalSince(leftAt) > 30 * 60 { Task { await shared.newSession() } }
            MainActor.assumeIsolated { ScreenTime.shared.start() }
        }
        monitor.pathUpdateHandler = { path in
            let network = path.status != .satisfied ? "offline" : path.usesInterfaceType(.wifi) ? "wifi"
                : path.usesInterfaceType(.cellular) ? "cellular" : "unknown"
            let now = Date()
            Task { await shared.networkChanged(to: network, at: now) }
        }
        monitor.start(queue: DispatchQueue(label: "buddy.telemetry.network", qos: .utility))
    }
    @MainActor private static var started = false
    nonisolated(unsafe) private static var leftAt: Date?
    private static let monitor = NWPathMonitor()

    // MARK: Interruptor de Yo
    static let optOutKey = "buddy.analyticsOff"
    static var analyticsEnabled: Bool { !UserDefaults.standard.bool(forKey: optOutKey) }
    static func setAnalytics(_ on: Bool) {
        UserDefaults.standard.set(!on, forKey: optOutKey)
        guard isOn else { return }
        Task { await shared.analyticsChanged() }
    }

    /// Cuenta eliminada: se borra lo pendiente y el teléfono estrena identificador.
    static func forget() {
        guard isOn else { return }
        Task { await shared.forget() }
    }

    // MARK: Peticiones que fallan
    /// Respuestas normales de la app (sin sesión, sin permiso, no existe, ya tomado): no son fallos.
    static func isFailure(_ status: Int) -> Bool { status >= 400 && ![401, 403, 404, 409].contains(status) }

    /// Envuelve una petición y apunta si falló. No cambia su resultado ni su error.
    static func watching(_ method: String = "GET", path: String, requestId: String?,
                         _ work: () async throws -> (Data, URLResponse)) async throws -> (Data, URLResponse) {
        guard isOn else { return try await work() }
        let t0 = Date()
        let feature = TelemetryEvent.Feature.from(method, path)
        let trace = requestId.map { $0.replacingOccurrences(of: "-", with: "").lowercased() }
        do {
            let r = try await work()
            let status = (r.1 as? HTTPURLResponse)?.statusCode
            // 401: la sesión se renueva y la petición se repite sola; se cuenta la segunda.
            if let feature, let status, status != 401 { used(feature, ok: (200..<300).contains(status)) }
            if let status, isFailure(status) {
                track(.apiFailed(route: TelemetryEvent.route(path), status: status, ms: Cronometro.ms(desde: t0), error: .http, trace: trace))
            }
            return r
        } catch {
            if let kind = failure(error) {
                if let feature { used(feature, ok: false) }
                track(.apiFailed(route: TelemetryEvent.route(path), status: nil, ms: Cronometro.ms(desde: t0), error: kind, trace: trace))
            }
            throw error
        }
    }

    /// nil = la petición se canceló porque la persona salió de la pantalla: no es un fallo.
    static func failure(_ error: Error) -> TelemetryEvent.APIError? {
        if error is CancellationError { return nil }
        switch (error as? URLError)?.code {
        case .cancelled: return nil
        case .timedOut: return .timeout
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff, .cannotFindHost,
             .dnsLookupFailed: return .offline
        default: return .other
        }
    }

    /// De qué es la foto, por su carpeta.
    static func photoContext(_ url: URL) -> TelemetryEvent.PhotoContext {
        let s = url.path.lowercased()
        if s.contains("avatar") { return .profile }
        if s.contains("memoir") || s.contains("journey") { return .trip }
        if s.contains("product") || s.contains("fincas") { return .product }
        return .place
    }
}

/// La cola: en memoria y en un archivo, con tope, y su envío en grupos de 50.
actor TelemetryRecorder {
    static let maxEvents = 1000, batchSize = 50, flushAt = 40
    private static let installKey = "buddy.telemetryInstall"

    private let file: URL, defaults: UserDefaults, url: URL
    private let send: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let now: @Sendable () -> Date
    private(set) var queue: [TelemetryRecord]
    private var session = UUID().uuidString.lowercased()
    private var network = "unknown"
    private var offlineSince: Date?
    private var sending = false
    private var failures = 0
    private var retryAfter = Date.distantPast
    private var saveTask: Task<Void, Never>?
    private let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    init(file: URL, defaults: UserDefaults, url: URL, now: @escaping @Sendable () -> Date = { Date() },
         send: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) {
        self.file = file; self.defaults = defaults; self.url = url; self.now = now; self.send = send
        // Un archivo roto no es un problema: se empieza de cero.
        queue = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([TelemetryRecord].self, from: $0) } ?? []
    }

    private var analyticsOn: Bool { !defaults.bool(forKey: Telemetry.optOutKey) }
    private var installId: String {
        if let id = defaults.string(forKey: Self.installKey) { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: Self.installKey)
        return id
    }

    func record(_ event: TelemetryEvent, at date: Date, screen: TelemetryEvent.Screen? = nil) async {
        guard event.category != .analytics || analyticsOn, event.hasValidIds else { return }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        queue.append(TelemetryRecord(
            event_id: UUID().uuidString.lowercased(), event: event.name, category: event.category, kind: event.kind,
            ts: stamp.string(from: date), session_id: session, install_id: installId, trace_id: event.trace,
            app_version: String((Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0").prefix(20)),
            os_version: "\(os.majorVersion).\(os.minorVersion)", device_class: "phone", network: network,
            screen: event.screen ?? screen?.rawValue, props: event.props))
        trim()
        scheduleSave()
        if queue.count >= Self.flushAt { await flush() }
    }

    /// Lleno: primero se van los de uso más viejos; los técnicos se quedan.
    private func trim() {
        while queue.count > Self.maxEvents {
            queue.remove(at: queue.firstIndex { $0.category == .analytics } ?? 0)
        }
    }

    /// Junta varias escrituras en una.
    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            await self?.save()
        }
    }

    private func save() {
        saveTask?.cancel(); saveTask = nil
        guard let data = try? JSONEncoder().encode(queue) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var f = file, v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? f.setResourceValues(v)
    }

    func newSession() { session = UUID().uuidString.lowercased() }

    func networkChanged(to new: String, at date: Date) async {
        let wasOffline = network == "offline"
        network = new
        if new == "offline", !wasOffline {
            offlineSince = date
            await record(.offlineChanged(offline: true, offlineMs: nil), at: date)
        } else if new != "offline", wasOffline {
            let ms = offlineSince.map { Int(date.timeIntervalSince($0) * 1000) }
            offlineSince = nil
            await record(.offlineChanged(offline: false, offlineMs: ms), at: date)
            await flush(force: true)
        }
    }

    func analyticsChanged() {
        if !analyticsOn { queue.removeAll { $0.category == .analytics } }
        save()
    }

    func forget() {
        queue = []
        defaults.removeObject(forKey: Self.installKey)
        newSession(); save()
    }

    /// Envía lo pendiente. `force` (salir de la app, volver la señal) no espera la pausa tras un fallo.
    func flush(force: Bool = false) async {
        save()
        guard !sending, !queue.isEmpty, network != "offline", force || now() >= retryAfter else { return }
        sending = true
        defer { sending = false; save() }
        while let first = queue.first {
            // El servidor acepta un solo identificador por envío.
            let batch = Array(queue.filter { $0.install_id == first.install_id }.prefix(Self.batchSize))
            let ids = Set(batch.map(\.event_id))
            struct Body: Encodable { let analytics_enabled: Bool; let events: [TelemetryRecord] }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            // Sin sesión ni token: los eventos no dicen quién es la persona.
            req.httpBody = try? JSONEncoder().encode(Body(analytics_enabled: analyticsOn, events: batch))
            let status = (try? await send(req)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
            switch status {
            case .some(200..<300), 400, 413:
                // 400/413: ese grupo nunca va a entrar; repetirlo solo gastaría datos.
                queue.removeAll { ids.contains($0.event_id) }
                failures = 0; retryAfter = .distantPast
            default:
                // Se queda guardado con el mismo event_id: el servidor ignora repetidos.
                failures += 1
                retryAfter = now().addingTimeInterval(min(30 * pow(2, Double(failures - 1)), 3600))
                return
            }
        }
    }
}

// MARK: – Interruptor «Ayudar a mejorar Buddy»

/// En Ajustes y en Yo sin cuenta: quien no tiene cuenta también puede apagarlo.
struct TelemetryChoiceRow: View {
    @State private var on = Telemetry.analyticsEnabled
    var body: some View {
        Toggle(isOn: $on) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ayudar a mejorar Buddy").font(.system(size: 15, weight: .medium)).foregroundStyle(Color.verde900)
                Text("Nos dice qué pantallas y funciones se usan, cuánto tiempo y dónde la app se traba, sin tu nombre, tus mensajes ni lo que escribes. Los avisos de errores y de velocidad se envían siempre.")
                    .font(.system(size: 13)).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(Color.brand)
        .padding(16)
        .onChange(of: on) { _, v in Haptic.select(); Telemetry.setAnalytics(v) }
    }
}

// MARK: – Ubicación fuera de la dirección

/// La ubicación exacta iba en la dirección de la petición (?lat=…&lng=…) y el
/// registro de Heroku guarda esa dirección. Viaja en una cabecera, que no se guarda.
enum PrivatePoint {
    static let header = "X-Buddy-Point"
    /// Encendido el 17 Dic 2026: buddy-core v424 ya lee la cabecera. `var` solo para las pruebas.
    nonisolated(unsafe) static var isOn = true

    static func split(_ path: String) -> (path: String, point: String?) {
        guard let q = path.firstIndex(of: "?") else { return (path, nil) }
        var lat: Substring?, lng: Substring?
        let rest = path[path.index(after: q)...].split(separator: "&").filter { part in
            if part.hasPrefix("lat=") { lat = part.dropFirst(4); return false }
            if part.hasPrefix("lng=") { lng = part.dropFirst(4); return false }
            return true
        }
        guard let lat, let lng, Double(lat) != nil, Double(lng) != nil else { return (path, nil) }
        return (path[..<q] + (rest.isEmpty ? "" : "?" + rest.joined(separator: "&")), "\(lat),\(lng)")
    }
}
