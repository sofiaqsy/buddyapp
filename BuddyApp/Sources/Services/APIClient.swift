import Foundation
import CoreLocation   // distancias en los logs de diagnóstico del carrusel

// MARK: – API Client
// All communication with buddy-core backend

final class APIClient {

    static let shared = APIClient()

    let baseURL = "https://buddy-core-504b393f8333.herokuapp.com/v1"
    let anonKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InZpcmhjamZ1Z2Zoa3Nrenpxa2NlIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODEwMjI5MzMsImV4cCI6MjA5NjU5ODkzM30.E4mk6bcNal61wLN6zvj2TVgSoVdo2ka_2OdX56jBwsk"
    let supabaseURL = "https://virhcjfugfhkskzzqkce.supabase.co"

    // URLSession con timeouts agresivos para redes de hotel/aeropuerto.
    // 15 s por request individual, 30 s máximo total — falla rápido y deja
    // que la capa de llamada decida si reintentar o mostrar un error.
    // `var` solo para que las pruebas puedan poner un servidor falso
    // (BuddyAppTests/APIClientTests). La app nunca la cambia.
    static var session: URLSession = URLSession(configuration: makeConfiguration())

    /// Subida de fotos (Keyla, 25 Nov 2026): en 3G lento una foto tarda más de
    /// 30 s y la sesión normal la cortaba. Aquí: 60 s sin avance, 5 min en total.
    static var uploadSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest  = 60
        cfg.timeoutIntervalForResource = 300
        cfg.waitsForConnectivity = true
        return URLSession(configuration: cfg)
    }()

    static func makeConfiguration() -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest  = 15
        cfg.timeoutIntervalForResource = 30
        cfg.waitsForConnectivity = false
        return cfg
    }

    private var headers: [String: String] {
        // Priority: Traveler JWT (guest or verified) → anon key
        let token = TravelerService.shared.token ?? anonKey
        return [
            "Content-Type":  "application/json",
            "Authorization": "Bearer \(token)"
        ]
    }

    private init() {}

    /// Solo pruebas: reemplaza la renovación de sesión del camino 401, para no
    /// tocar la sesión real. La app nunca lo usa (nil).
    var refreshOverride: (() async -> Bool)? = nil

    // MARK: – Deduplicación de peticiones en vuelo
    //
    // Cuatro vistas piden /matching/matches en el arranque y tres piden
    // /travelers/me/journeys; context, recent-help y destinations se repiten
    // igual. Cada una es dueña de su propia carga, así que la única capa donde
    // se pueden juntar sin decidir todavía quién manda es esta.
    //
    // Esto NO es un cache: solo las peticiones que se solapan EN EL TIEMPO
    // comparten respuesta. Una petición cinco segundos después vuelve a salir a
    // la red, que es justo lo que queremos en esta etapa.
    //
    // Solo GET. Un POST/PATCH/DELETE repetido es una acción repetida del
    // usuario, no la misma lectura: unirlos perdería una de las dos.
    private actor InFlightRequests {
        private var tasks: [String: Task<(Data, HTTPURLResponse), Error>] = [:]

        func run(key: String,
                 operation: @escaping @Sendable () async throws -> (Data, HTTPURLResponse)
        ) async throws -> (Data, HTTPURLResponse) {
            if let existing = tasks[key] {
                dlog("🔗 [APIClient] \(key) — ya en vuelo, me engancho")
                return try await existing.value
            }
            let task = Task { try await operation() }
            tasks[key] = task
            // La entrada se borra pase lo que pase —éxito, error, timeout o
            // cancelación—. Si quedara viva, ese path no volvería a pedirse
            // nunca: todos se engancharían para siempre a una tarea muerta.
            do {
                let result = try await task.value
                tasks[key] = nil
                return result
            } catch {
                tasks[key] = nil
                throw error
            }
        }
    }

    private let inFlight = InFlightRequests()

    // La deduplicación vive ahora en TravelerService.forceRefresh y en
    // AuthService.tryRefresh, cada una tras un RefreshCoalescer.
    //
    // Antes se intentaba aquí con un `Task?` en esta clase, y no funcionaba:
    // APIClient no está aislado, así que varias peticiones en 401 leían la
    // propiedad nil a la vez y cada una lanzaba su refresh. Y aunque hubiera
    // funcionado, solo cubría este camino — el bucle SSE de ConexionesView y
    // validateSession llaman a forceRefresh directamente y se la saltaban.
    // Coalescer abajo cubre los tres.
    private func sharedRefresh() async -> Bool {
        if let tid = TravelerService.shared.travelerId,
           (try? await TravelerService.shared.forceRefresh(travelerId: tid)) != nil {
            return true
        }
        let ok = await AuthService.shared.tryRefresh()
        if !ok {
            // All refresh paths exhausted. forceRefresh already called clearSession()
            // if it had a chance to run; call it again defensively so Session.hasSession
            // is guaranteed false before we fire the notification.
            // expireSession y no clearSession: una cuenta verificada se conserva
            // y se pide login; solo un guest se borra entero.
            TravelerService.shared.expireSession()
            await MainActor.run {
                NotificationCenter.default.post(name: .sessionExpired, object: nil)
            }
        }
        return ok
    }

    // MARK: – Generic request

    func request<T: Decodable>(
        path: String,
        method: String = "GET",
        body: [String: Any]? = nil,
        isRetry: Bool = false,
        rawSink: (@Sendable (Data) -> Void)? = nil
    ) async throws -> T {
        // `path` completo sigue siendo la clave para juntar peticiones y para HomeBootstrap.
        let privado = PrivatePoint.isOn ? PrivatePoint.split(path) : (path: path, point: nil)
        guard let url = URL(string: baseURL + privado.path) else {
            throw APIError.invalidURL
        }

        // Ensure a Traveler session exists for write operations on traveler-owned resources.
        // Read-only paths (GET /destinations, GET /feed, etc.) work with the anon key.
        // This creates a guest Traveler lazily on the first meaningful action.
        let writeMethods = ["POST", "PATCH", "PUT", "DELETE"]
        // Lecturas también: casi todo /v1 exige token (requireAuth). Sin esto,
        // en el primer arranque Inicio pedía journeys, productos y fotos sin
        // sesión, recibía 401 y mostraba "No pudimos cargar".
        if !writeMethods.contains(method), !Session.hasSession, !TravelerService.shared.hasSession {
            if (try? await TravelerService.shared.ensureSession()) != nil {
                await MainActor.run {
                    NotificationCenter.default.post(name: .travelerSessionCreated, object: nil)
                }
            }
        }
        let needsIdentity = writeMethods.contains(method) && !Session.hasSession
        if needsIdentity, !TravelerService.shared.hasSession {
            dlog("🌐 [APIClient] → lazy session creation triggered by \(method) \(path)")
            let token = try await TravelerService.shared.ensureSession()
            dlog("🧳 [APIClient] guest session created")
            await MainActor.run {
                // Sync AuthState so views react (e.g. tabs update their empty state)
                NotificationCenter.default.post(name: .travelerSessionCreated, object: nil)
            }
        }

        if !isRetry { await TravelerService.shared.refreshTokenIfExpiring() }

        let reqId = UUID().uuidString
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        req.httpMethod = method
        req.setValue(reqId, forHTTPHeaderField: "X-Request-ID")
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        if let punto = privado.point { req.setValue(punto, forHTTPHeaderField: PrivatePoint.header) }

        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        let (data, http): (Data, HTTPURLResponse)
        var desdeBootstrap: Data? = nil
        if method == "GET", !isRetry {
            desdeBootstrap = await HomeBootstrap.shared.datos(para: path)
        }
        if let hit = desdeBootstrap,
           let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) {
            dlog("⚡️ [bootstrap] \(path) servido desde /home/bootstrap")
            (data, http) = (hit, ok)
        } else if method == "GET" {
            // Copia inmutable: capturar `req` (var) en un closure concurrente
            // es un aviso hoy y un error en Swift 6.
            let peticion = req
            let enviar: @Sendable () async throws -> (Data, HTTPURLResponse) = {
                dlog("🌐 [APIClient] \(method) \(path) reqId=\(reqId.prefix(8))")
                let t0 = Date()
                let (d, r) = try await Telemetry.watching(method, path: path, requestId: reqId) { try await APIClient.session.data(for: peticion) }
                dlog("⏱️ [tiempo] \(method) \(path) \(Cronometro.ms(desde: t0))ms")
                guard let h = r as? HTTPURLResponse else { throw APIError.unknown }
                return (d, h)
            }
            (data, http) = try await inFlight.run(key: "GET \(path)", operation: enviar)
        } else {
            dlog("🌐 [APIClient] \(method) \(path) reqId=\(reqId.prefix(8))")
            let t0 = Date()
            let enviada = req
            let (d, response) = try await Telemetry.watching(method, path: path, requestId: reqId) { try await APIClient.session.data(for: enviada) }
            dlog("⏱️ [tiempo] \(method) \(path) \(Cronometro.ms(desde: t0))ms")
            guard let h = response as? HTTPURLResponse else { throw APIError.unknown }
            (data, http) = (d, h)
            // Una escritura cambia lo que el servidor devolvería: lo servido
            // desde /home/bootstrap ya no es de fiar.
            await HomeBootstrap.shared.invalidar(tras: path)
        }

        if http.statusCode == 401, !isRetry {
            dlog("🔑 [APIClient] \(method) \(path) → 401 reqId=\(reqId.prefix(8)) — attempting refresh")
            let refreshed = await (refreshOverride != nil ? refreshOverride!() : sharedRefresh())
            if refreshed {
                return try await request(path: path, method: method, body: body, isRetry: true, rawSink: rawSink)
            } else {
                throw APIError.server(401, "Session expired")
            }
        }

        guard (200..<300).contains(http.statusCode) else {
            let errResp = try? JSONDecoder().decode(APIErrorResponse.self, from: data)
            dlog("❌ [APIClient] \(method) \(path) → \(http.statusCode) reqId=\(reqId.prefix(8)) error=\(errResp?.error ?? "nil")")
            if http.statusCode == 409, errResp?.error == "active_request_exists" {
                throw APIError.activeRequestExists(requestId: errResp?.request_id)
            }
            if http.statusCode == 403, errResp?.error == "priority_window_active" {
                throw APIError.priorityWindowActive(secondsRemaining: errResp?.seconds_remaining ?? 0)
            }
            if http.statusCode == 409, errResp?.error == "already_taken" {
                throw APIError.alreadyTaken
            }
            throw APIError.server(http.statusCode, errResp?.error ?? "Unknown error")
        }

        // 204 no trae cuerpo — intentar decodificarlo como JSON siempre falla
        // (DecodingError, no un error de red) y ese fallo se confundía con
        // "sin conexión" en el caller. Es una respuesta legítima (p. ej.
        // POST /location/resolve sin match): el caller decide qué significa.
        if http.statusCode == 204 { throw APIError.noContent }

        do {
            let decoded = try JSONDecoder.buddy.decode(T.self, from: data)
            rawSink?(data)
            return decoded
        } catch {
            let preview = String(data: data.prefix(500), encoding: .utf8) ?? "<non-UTF8>"
            dlog("❌ [APIClient] decode \(T.self) failed [\(path)] reqId=\(reqId.prefix(8)): \(error)\nraw: \(preview)")
            Telemetry.track(.apiFailed(route: TelemetryEvent.route(path), status: http.statusCode, ms: 0, error: .decode,
                                       trace: reqId.replacingOccurrences(of: "-", with: "").lowercased()))
            throw error
        }
    }

    func requestVoid(
        path: String,
        method: String = "PATCH",
        body: [String: Any]? = nil,
        isRetry: Bool = false
    ) async throws {
        guard let url = URL(string: baseURL + path) else { throw APIError.invalidURL }
        if !isRetry { await TravelerService.shared.refreshTokenIfExpiring() }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        req.httpMethod = method
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let enviada = req
        let (data, response) = try await Telemetry.watching(method, path: path, requestId: nil) { try await APIClient.session.data(for: enviada) }
        guard let http = response as? HTTPURLResponse else { throw APIError.unknown }

        if http.statusCode == 401, !isRetry {
            let refreshed = await sharedRefresh()
            if refreshed {
                try await requestVoid(path: path, method: method, body: body, isRetry: true)
            } else {
                throw APIError.server(401, "Session expired")
            }
            return
        }

        guard (200..<300).contains(http.statusCode) else {
            let msg = (try? JSONDecoder().decode(APIErrorResponse.self, from: data))?.error
            throw APIError.server(http.statusCode, msg ?? "Unknown error")
        }
    }

    // MARK: – RPC (Supabase backend functions)

    /// Call a Supabase RPC function and get the result.
    /// Used for PostGIS queries like is_point_in_destination(lat, lng, destId).
    func callRPC(
        _ functionName: String,
        params: [String: Any]
    ) async throws -> Any {
        guard let url = URL(string: baseURL + "/rpc/\(functionName)") else {
            throw APIError.invalidURL
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        req.httpMethod = "POST"
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        req.httpBody = try JSONSerialization.data(withJSONObject: params)

        dlog("🔌 [APIClient] RPC \(functionName) — params: \(params)")
        let (data, response) = try await APIClient.session.data(for: req)

        guard let http = response as? HTTPURLResponse else {
            throw APIError.unknown
        }

        guard (200..<300).contains(http.statusCode) else {
            let msg = (try? JSONDecoder().decode(APIErrorResponse.self, from: data))?.error
            dlog("❌ [APIClient] RPC \(functionName) → \(http.statusCode): \(msg ?? "Unknown error")")
            throw APIError.server(http.statusCode, msg ?? "Unknown error")
        }

        // Parse JSON response (could be bool, number, object, array, etc.)
        // JSONSerialization fails on primitives, so try it, then fall back to string parsing
        if let obj = try? JSONSerialization.jsonObject(with: data) {
            return obj
        }

        // Fall back: parse as string for primitives (true, false, numbers)
        if let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespaces) {
            if str == "true" { return true }
            if str == "false" { return false }
            if let num = Int(str) { return num }
            if let num = Double(str) { return num }
            return str
        }

        throw APIError.unknown
    }

    // MARK: – Destinations

    // Respuesta paginada del backend { items, total, limit, offset }
    private struct DestinationsPage: Decodable {
        let items: [APIDestination]
        let total: Int
    }

    /// Abre la conexión con buddy-core (DNS + TCP + TLS) antes de que haga
    /// falta. Desde España cada conexión nueva cuesta ~1.5 s de handshakes; el
    /// bootstrap medía 295 ms en el servidor y 1975 ms en el teléfono. Usa la
    /// misma URLSession que las peticiones, así que la conexión se reutiliza.
    func precalentar() {
        guard let raiz = URL(string: baseURL)?.deletingLastPathComponent() else { return }
        var req = URLRequest(url: raiz.appendingPathComponent("health"))
        req.httpMethod = "HEAD"
        req.timeoutInterval = 8
        Task.detached(priority: .utility) {
            _ = try? await APIClient.session.data(for: req)
        }
    }

    /// Respuesta cruda de /home/bootstrap. La decodifica HomeBootstrap, que
    /// reparte cada parte a la petición normal que la pide.
    func fetchHomeBootstrapRaw(lat: Double?, lng: Double?) async throws -> Data {
        struct Sobre: Decodable { let ts: String? }
        var path = "/home/bootstrap"
        if let lat, let lng { path += "?lat=\(lat)&lng=\(lng)&radius_km=15" }
        final class Caja: @unchecked Sendable { var data: Data? }
        let caja = Caja()
        let _: Sobre = try await request(path: path, rawSink: { caja.data = $0 })
        guard let data = caja.data else { throw APIError.unknown }
        return data
    }

    // Carga inicial: primeras 50 destinaciones (suficiente para pickers rápidos)
    func fetchDestinations() async throws -> [APIDestination] {
        let page: DestinationsPage = try await request(path: "/destinations?limit=5")
        return page.items
    }

    // Búsqueda paginada — usada por el DestinationPickerSheet
    func searchDestinations(query: String, limit: Int = 20, offset: Int = 0) async throws -> (items: [APIDestination], total: Int) {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let path = "/destinations?q=\(encoded)&limit=\(limit)&offset=\(offset)"
        let page: DestinationsPage = try await request(path: path)
        return (page.items, page.total)
    }

    func fetchDestination(id: String) async throws -> APIDestination {
        try await request(path: "/destinations/\(id)")
    }

    // MARK: – Place Search (unified: destination + place table)

    private struct PlaceSearchResponse: Decodable {
        let items: [APIPlaceResult]
    }

    func searchPlaces(query: String) async throws -> [APIPlaceResult] {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let response: PlaceSearchResponse = try await request(path: "/search/places?q=\(encoded)")
        dlog("🔍 [APIClient] searchPlaces q=\(query) → \(response.items.count) results")
        return response.items
    }

    // MARK: – Places

    func fetchPlaces(destinationId: String) async throws -> [APIPlace] {
        try await request(path: "/places?destination_id=\(destinationId)")
    }

    func fetchDestinationContext(id: String) async throws -> APIPlaceContext {
        let encodedId = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let ctx: APIPlaceContext = try await request(path: "/destinations/\(encodedId)/context")
        dlog("📍 [APIClient] destinationContext id=\(id.prefix(8)) → buddies=\(ctx.buddies) stories=\(ctx.stories) status=\(ctx.status)")
        return ctx
    }

    /// Buddies aprobados de un destino, con nombre y avatar — no solo el
    /// conteo. Alimenta la pestaña "Buddies" del detalle de un lugar.
    func fetchDestinationBuddies(id: String) async throws -> [APIPlaceBuddy] {
        let encodedId = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let res: APIDestinationBuddiesResponse = try await request(path: "/destinations/\(encodedId)/buddies")
        dlog("👥 [APIClient] destinationBuddies id=\(id.prefix(8)) → \(res.buddies.count)")
        return res.buddies
    }

    /// `lat/lng`: con el punto del viajero, el conteo de buddies es por
    /// cobertura de ese punto y no solo por pertenencia al destino.
    func fetchPlaceContext(id: String, source: String, lat: Double? = nil, lng: Double? = nil) async throws -> APIPlaceContext {
        let encodedId = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let punto = (lat != nil && lng != nil) ? String(format: "&lat=%.5f&lng=%.5f", lat!, lng!) : ""
        let ctx: APIPlaceContext = try await request(path: "/places/\(encodedId)/context?source=\(source)\(punto)")
        dlog("🏙 [APIClient] placeContext id=\(id) source=\(source) → buddies=\(ctx.buddies) stories=\(ctx.stories) status=\(ctx.status)")
        return ctx
    }

    func fetchPlaceGuide(id: String, source: String) async throws -> APIPlaceGuide {
        let encodedId = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        dlog("🗺️ [APIClient] fetchPlaceGuide id=\(id.prefix(8)) source=\(source)")
        return try await request(path: "/places/\(encodedId)/guide?source=\(source)")
    }

    func deleteSpot(id: String) async throws {
        let encodedId = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        dlog("🗑️ [APIClient] deleteSpot id=\(id.prefix(8))")
        try await requestVoid(path: "/places/\(encodedId)", method: "DELETE")
    }

    func fetchGuideSpots(id: String, source: String, cursor: String? = nil, limit: Int = 20) async throws -> APIPlaceGuideSpotsPage {
        let encodedId = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        var path = "/places/\(encodedId)/guide/spots?source=\(source)&limit=\(limit)"
        if let c = cursor?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            path += "&cursor=\(c)"
        }
        dlog("📋 [APIClient] fetchGuideSpots id=\(id.prefix(8)) cursor=\(cursor?.prefix(8) ?? "nil")")
        return try await request(path: path)
    }

    /// Lugares dentro del rectángulo visible del mapa, de cualquier destino.
    func fetchSpotsInBounds(minLat: Double, minLng: Double, maxLat: Double, maxLng: Double, limit: Int = 150) async throws -> APISpotsInBoundsResponse {
        let f = { (v: Double) in String(format: "%.5f", v) }
        let path = "/places/in-bounds?min_lat=\(f(minLat))&min_lng=\(f(minLng))&max_lat=\(f(maxLat))&max_lng=\(f(maxLng))&limit=\(limit)"
        let res: APISpotsInBoundsResponse = try await request(path: path)
        dlog("🗺️ [APIClient] spotsInBounds → \(res.spots.count)\(res.truncated == true ? " (recortado)" : "")\(res.tooWide == true ? " (área demasiado grande)" : "")")
        return res
    }

    // MARK: – Descubrimiento con Google (después de pintar el Inicio)

    /// Lugares de Google a ≤ 10 km. Lo pide el Inicio DESPUÉS de pintarse; si
    /// falla (apagado, sin permiso, sin red, cuota), el Inicio sigue con la
    /// comunidad. 404 = función apagada o usuario fuera de la lista de testers.
    func fetchGoogleDiscover(lat: Double, lng: Double) async throws -> APIDiscoverResponse {
        let path = "/feed/discover?lat=\(String(format: "%.5f", lat))&lng=\(String(format: "%.5f", lng))"
        let res: APIDiscoverResponse = try await request(path: path)
        dlog("🧭 [APIClient] discover → \(res.items.count)")
        return res
    }

    // MARK: – Fotos de Google (bajo demanda; nunca al cargar el Home)

    /// Fotos de Google de un lugar. Lanza si el servidor las tiene apagadas o
    /// falla: quien llama muestra "sin fotos" y el Home sigue como siempre.
    func fetchGooglePlacePhotos(spotId: String) async throws -> APIGooglePlacePhotos {
        let encoded = spotId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? spotId
        let res: APIGooglePlacePhotos = try await request(path: "/places/google/spot-photos/\(encoded)")
        dlog("🖼️ [APIClient] googlePhotos → \(res.photos.count)")
        return res
    }

    /// Una imagen de Google, SOLO en memoria: sesión efímera sin URLCache y sin
    /// pasar por ImageCache (que escribe a disco). Los términos de Google no
    /// permiten guardar su contenido; la imagen vive mientras se ve en pantalla.
    private static let googleImageSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 20
        return URLSession(configuration: cfg)
    }()

    func fetchGooglePhotoData(imagePath: String) async throws -> Data {
        // Solo la ruta que da el backend: la sesión no viaja a ningún otro sitio.
        // baseURL termina en "/v1" y la ruta del backend ya empieza por "/v1".
        guard GooglePhotoSupport.isValidImagePath(imagePath), baseURL.hasSuffix("/v1"),
              let url = URL(string: String(baseURL.dropLast(3)) + imagePath)
        else { throw APIError.invalidURL }
        await TravelerService.shared.refreshTokenIfExpiring()
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        req.setValue("Bearer \(TravelerService.shared.token ?? anonKey)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await APIClient.googleImageSession.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty else { throw APIError.unknown }
        return data
    }

    func createSpot(destinationId: String, name: String, lat: Double, lng: Double, placeType: String? = nil) async throws -> APIPlaceGuideSpot {
        dlog("➕ [APIClient] createSpot dest=\(destinationId.prefix(8)) name=\"\(name)\"")
        var body: [String: Any] = ["destinationId": destinationId, "name": name, "lat": lat, "lng": lng]
        if let t = placeType { body["placeType"] = t }
        return try await request(path: "/places", method: "POST", body: body)
    }

    func updateSpot(id: String, name: String? = nil, lat: Double? = nil, lng: Double? = nil, placeType: String? = nil) async throws -> APIPlaceGuideSpot {
        let encodedId = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        dlog("✏️ [APIClient] updateSpot id=\(id.prefix(8))")
        var body: [String: Any] = [:]
        if let n = name     { body["name"] = n }
        if let la = lat     { body["lat"]  = la }
        if let ln = lng     { body["lng"]  = ln }
        if let t = placeType { body["placeType"] = t }
        return try await request(path: "/places/\(encodedId)", method: "PATCH", body: body)
    }

    // MARK: – Favorites (per-user)

    /// Favoritos POR TRIP — lista de place_id (strings) del journey.
    func fetchFavorites(journeyId: String) async throws -> [String] {
        try await request(path: "/favorites/\(journeyId)")
    }
    func addFavorite(journeyId: String, placeId: String) async throws {
        try await requestVoid(path: "/favorites/\(journeyId)/\(placeId)", method: "POST")
    }
    func removeFavorite(journeyId: String, placeId: String) async throws {
        try await requestVoid(path: "/favorites/\(journeyId)/\(placeId)", method: "DELETE")
    }

    // MARK: – Generic helpers (for services like PushService)

    func post(path: String, body: [String: Any]) async throws -> [String: Any] {
        _ = try? await requestVoid(path: path, method: "POST", body: body)
        return [:]
    }

    func delete(path: String, body: [String: Any]? = nil) async throws {
        try await requestVoid(path: path, method: "DELETE", body: body)
    }
}

// MARK: – Errors

enum APIError: LocalizedError {
    case invalidURL
    case server(Int, String)
    case unknown
    /// 409 de POST /matching/request — el traveler ya tiene una solicitud
    /// activa. El backend manda el request_id a propósito para que el
    /// cliente pueda RETOMAR esa búsqueda en vez de mostrar un error sin
    /// salida (espejo de ActiveRequestExists en Android).
    case activeRequestExists(requestId: String?)
    /// 403 de POST /matching/match — "Solicitudes de ayuda": el candidato oficial
    /// todavía tiene su ventana de exclusividad, otro buddy no puede aceptar aún.
    case priorityWindowActive(secondsRemaining: Int)
    /// 409 de POST /matching/match — otro buddy ganó la carrera (dos buddies
    /// aceptaron casi al mismo tiempo tras liberarse la solicitud).
    case alreadyTaken
    /// 204 sin cuerpo — respuesta legítima (p. ej. POST /location/resolve
    /// cuando el punto no cae en ningún destino conocido). Antes esto se
    /// intentaba decodificar como JSON vacío y tiraba un DecodingError que
    /// resolveLocation no reconocía: quedaba como "red caída" en los logs
    /// cuando en realidad era "sin match", algo normal y esperado.
    case noContent

    var errorDescription: String? {
        switch self {
        case .invalidURL:         return "URL inválida."
        case .server(let c, let m): return "Error \(c): \(m)"
        case .unknown:            return "Error desconocido."
        case .activeRequestExists: return "Ya tienes una solicitud activa."
        case .priorityWindowActive: return "Otro buddy tiene prioridad por unos segundos más."
        case .alreadyTaken:        return "Esta solicitud ya fue tomada por otro buddy."
        case .noContent:           return "Sin contenido."
        }
    }
}

struct APIErrorResponse: Decodable { let error: String; let request_id: String?; let seconds_remaining: Int? }
struct EmptyResponse: Decodable {}

// MARK: – Multipart form-data helper

extension Data {
    /// Appends one multipart file part including headers and the file bytes.
    /// Call `append("--\(boundary)--\r\n")` after the last part to close the body.
    mutating func appendMultipart(boundary: String, name: String,
                                  filename: String, mime: String, data: Data) {
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n")
        append("Content-Type: \(mime)\r\n\r\n")
        append(data)
        append("\r\n")
    }

    mutating func append(_ string: String) {
        if let d = string.data(using: .utf8) { append(d) }
    }
}

// MARK: – JSON Decoder with date strategy

extension JSONDecoder {
    static let buddy: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let str = try decoder.singleValueContainer().decode(String.self)
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = f.date(from: str) { return date }
            f.formatOptions = [.withInternetDateTime]
            if let date = f.date(from: str) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid date: \(str)"))
        }
        return d
    }()
}


// MARK: – /home/bootstrap

/// Un solo viaje de red para lo que el Home pide al arrancar.
///
/// Cada petición HTTPS a buddy-core cuesta ~1 s de red pura (medido con /health
/// desde España) aunque el servidor tarde 60 ms; el Home lanzaba una docena.
/// `preparar` pide /home/bootstrap una vez y guarda cada parte. Las peticiones
/// normales de siempre (journeys, matches, destinos, place-shares,
/// recent-help-nearby) ESPERAN ese viaje si está en curso y se sirven de él:
/// ni los stores ni las vistas cambian.
///
/// Fallo seguro: si el bootstrap falla o tarda más de 6 s, o una parte no
/// coincide (otra ubicación, otro límite), la petición sale sola a la red como
/// antes. Cualquier escritura invalida todo.
actor HomeBootstrap {
    static let shared = HomeBootstrap()

    private struct Entrada { let data: Data; let hasta: Date }
    private var entradas: [String: Entrada] = [:]
    private var pendiente: Task<Void, Never>?
    private var lat: Double?
    private var lng: Double?

    /// Una respuesta servida de aquí no debe vivir mucho: cubre el arranque,
    /// no es un cache general.
    private let vida: TimeInterval = 8
    private let esperaMaxima: UInt64 = 6_000_000_000

    /// Nombre de la parte que cubre esta ruta, o nil si no la cubre.
    private static func parte(de path: String) -> String? {
        if path == "/travelers/me/journeys" { return "journeys" }
        if path == "/matching/matches"      { return "matches" }
        if path == "/destinations?limit=5"  { return "destinations" }
        if path.hasPrefix("/feed/place-shares?limit=12") { return "placeShares" }
        if path.hasPrefix("/matching/recent-help-nearby?") && path.hasSuffix("radius_km=15") { return "recentHelpNearby" }
        if path == "/matching/my-offers"           { return "myOffers" }
        if path == "/matching/requests/for-buddy"  { return "forBuddy" }
        if path == "/matching/my-request"          { return "myRequest" }
        // recent-help de un destino: "/matching/recent-help/<id>" (sin query).
        // El "/" final lo distingue de recent-help-nearby.
        if path.hasPrefix("/matching/recent-help/"), !path.contains("?") {
            return "recentHelp:" + path.dropFirst("/matching/recent-help/".count)
        }
        return nil
    }

    private static func coordenadas(de path: String) -> (Double, Double)? {
        guard let c = URLComponents(string: "https://x" + path),
              let la = c.queryItems?.first(where: { $0.name == "lat" })?.value.flatMap(Double.init),
              let lo = c.queryItems?.first(where: { $0.name == "lng" })?.value.flatMap(Double.init)
        else { return nil }
        return (la, lo)
    }

    /// Arranca el viaje. Vuelve en cuanto queda registrado (no espera la
    /// respuesta): así cualquier petición que llegue después ya lo ve en curso.
    func preparar(lat: Double?, lng: Double?) {
        if pendiente != nil { return }
        // Mismo punto (a ~200 m): las coordenadas del GPS y las de loadData
        // difieren en decimales sueltos, y eso no justifica otro viaje.
        func cerca(_ a: Double?, _ b: Double?) -> Bool {
            switch (a, b) {
            case (nil, nil): return true
            case let (x?, y?): return abs(x - y) < 0.002
            default: return false
            }
        }
        if let e = entradas.values.first, e.hasta > Date(), cerca(self.lat, lat), cerca(self.lng, lng) { return }
        self.lat = lat; self.lng = lng
        entradas.removeAll()
        let t0 = Date()
        let limite = esperaMaxima
        pendiente = Task {
            let crudo: Data? = await withTaskGroup(of: Data?.self) { grupo in
                grupo.addTask { try? await APIClient.shared.fetchHomeBootstrapRaw(lat: lat, lng: lng) }
                grupo.addTask { try? await Task.sleep(nanoseconds: limite); return nil }
                let primero = await grupo.next() ?? nil
                grupo.cancelAll()
                return primero
            }
            await self.guardar(crudo, desde: t0)
        }
    }

    private func guardar(_ crudo: Data?, desde t0: Date) {
        defer { pendiente = nil }
        guard let crudo,
              let raiz = try? JSONSerialization.jsonObject(with: crudo) as? [String: Any],
              let partes = raiz["parts"] as? [String: Any] else {
            dlog("⚠️ [bootstrap] sin respuesta útil (\(Int(Date().timeIntervalSince(t0) * 1000))ms) — cada petición sale sola")
            return
        }
        let hasta = Date().addingTimeInterval(vida)
        var guardadas: [String] = []
        for (nombre, valor) in partes {
            guard let p = valor as? [String: Any],
                  (p["status"] as? Int).map({ (200..<300).contains($0) }) == true,
                  let contenido = p["data"], !(contenido is NSNull),
                  JSONSerialization.isValidJSONObject(contenido) || contenido is String,
                  let data = try? JSONSerialization.data(withJSONObject: contenido, options: [.fragmentsAllowed])
            else { continue }
            entradas[nombre] = Entrada(data: data, hasta: hasta)
            guardadas.append(nombre)
        }
        dlog("⚡️ [bootstrap] listo en \(Int(Date().timeIntervalSince(t0) * 1000))ms — partes: \(guardadas.sorted().joined(separator: ", "))")
    }

    /// Los datos de esta ruta si el bootstrap los trae (esperándolo si está en
    /// curso), o nil para que la petición salga a la red.
    func datos(para path: String) async -> Data? {
        guard let nombre = Self.parte(de: path) else { return nil }
        if let pendiente { await pendiente.value }
        guard let e = entradas[nombre], e.hasta > Date() else { return nil }
        // place-shares y recent-help-nearby dependen de la ubicación: solo se
        // sirven si es (casi) la misma con la que se pidió el bootstrap.
        if nombre == "placeShares" || nombre == "recentHelpNearby" {
            let pedida = Self.coordenadas(de: path)
            switch (pedida, lat, lng) {
            case let (c?, la?, lo?):
                if abs(c.0 - la) > 0.002 || abs(c.1 - lo) > 0.002 { return nil }
            case (nil, nil, _):
                break
            default:
                return nil
            }
        }
        return e.data
    }

    /// POST que en realidad solo LEEN (resolver una ubicación no cambia nada
    /// de lo que trae el bootstrap): no lo invalidan. Tirar todo por un
    /// /location/resolve mandaba a la red la petición siguiente que el
    /// bootstrap ya traía.
    private static let escriturasFalsas = ["/location/", "/places/resolve", "/notifications/"]

    func invalidar(tras path: String) {
        guard !entradas.isEmpty else { return }
        if Self.escriturasFalsas.contains(where: { path.hasPrefix($0) }) { return }
        entradas.removeAll()
    }
}
