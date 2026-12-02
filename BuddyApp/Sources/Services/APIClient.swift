import Foundation
import CoreLocation   // distancias en los logs de diagnóstico del carrusel

// MARK: – API Client
// All communication with buddy-core backend

final class APIClient {

    static let shared = APIClient()

    let baseURL = "https://buddy-core-504b393f8333.herokuapp.com/v1"
    private let anonKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InZpcmhjamZ1Z2Zoa3Nrenpxa2NlIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODEwMjI5MzMsImV4cCI6MjA5NjU5ODkzM30.E4mk6bcNal61wLN6zvj2TVgSoVdo2ka_2OdX56jBwsk"
    private let supabaseURL = "https://virhcjfugfhkskzzqkce.supabase.co"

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

    private func request<T: Decodable>(
        path: String,
        method: String = "GET",
        body: [String: Any]? = nil,
        isRetry: Bool = false,
        rawSink: (@Sendable (Data) -> Void)? = nil
    ) async throws -> T {
        guard let url = URL(string: baseURL + path) else {
            throw APIError.invalidURL
        }

        // Ensure a Traveler session exists for write operations on traveler-owned resources.
        // Read-only paths (GET /destinations, GET /feed, etc.) work with the anon key.
        // This creates a guest Traveler lazily on the first meaningful action.
        let writeMethods = ["POST", "PATCH", "PUT", "DELETE"]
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
                let (d, r) = try await APIClient.session.data(for: peticion)
                dlog("⏱️ [tiempo] \(method) \(path) \(Cronometro.ms(desde: t0))ms")
                guard let h = r as? HTTPURLResponse else { throw APIError.unknown }
                return (d, h)
            }
            (data, http) = try await inFlight.run(key: "GET \(path)", operation: enviar)
        } else {
            dlog("🌐 [APIClient] \(method) \(path) reqId=\(reqId.prefix(8))")
            let t0 = Date()
            let (d, response) = try await APIClient.session.data(for: req)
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
        let (data, response) = try await APIClient.session.data(for: req)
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

    // MARK: – Journeys

    func fetchJourneyFeed() async throws -> [APIJourney] {
        try await request(path: "/journeys")
    }

    func fetchJourney(id: String) async throws -> APIJourney {
        try await request(path: "/journeys/\(id)")
    }

    func createJourney(
        destinationId: String? = nil,
        placeId: String? = nil,
        spotId: String? = nil,
        /// Sitios destacados al publicar (varios, solo etiquetas).
        spotIds: [String] = [],
        /// Sitios escritos a mano que no existen en Buddy (solo texto del trip).
        spotLabels: [String] = [],
        osmId: String? = nil,
        lat: Double? = nil,
        lng: Double? = nil,
        title: String? = nil,
        description: String? = nil,
        arrivalAt: Date? = nil,
        knowsHowToGet: Bool? = nil,
        hasLodging: Bool? = nil,
        // Explícito a propósito, aunque true ya sea el default del backend:
        // dentro de unos meses, alguien viendo un POST /journeys sin este
        // campo no sabría que existe un segundo comportamiento
        // (attachToTrip: false — "Compartir un lugar"). El contrato queda
        // siempre visible en el sitio de la llamada.
        attachToTrip: Bool = true
    ) async throws -> APIJourney {
        // Backend derives owner from the Traveler JWT — no identity param in body.
        var body: [String: Any] = ["attach_to_trip": attachToTrip]
        if let destinationId   { body["destination_id"]   = destinationId }
        if let placeId         { body["place_id"]         = placeId }
        if let spotId          { body["spot_id"]          = spotId }
        if !spotIds.isEmpty    { body["spot_ids"]         = spotIds }
        if !spotLabels.isEmpty { body["spot_labels"]      = spotLabels }
        if let osmId           { body["osm_id"]           = osmId }
        if let lat             { body["lat"]               = lat }
        if let lng             { body["lng"]               = lng }
        if let title           { body["title"]             = title }
        if let description, !description.isEmpty { body["description"] = description }
        if let arrivalAt       { body["arrival_at"]        = ISO8601DateFormatter().string(from: arrivalAt) }
        if let knowsHowToGet   { body["knows_how_to_get"] = knowsHowToGet }
        if let hasLodging      { body["has_lodging"]       = hasLodging }
        dlog("🧳 [APIClient] createJourney destination_id=\(destinationId ?? "nil") place_id=\(placeId ?? "nil") spot_id=\(spotId ?? "nil") osm_id=\(osmId ?? "nil") lat=\(lat.map { "\($0)" } ?? "nil") lng=\(lng.map { "\($0)" } ?? "nil") attach_to_trip=\(attachToTrip)")
        let journey: APIJourney = try await request(path: "/journeys", method: "POST", body: body)
        dlog("🧳 [APIClient] createJourney -> id=\(journey.id) status=\(journey.status ?? "nil") tripId=\(journey.tripId ?? "nil") spot=\(journey.spot?.name ?? "nil")")
        return journey
    }

    /// Spots CURADOS cerca de unas coordenadas, ordenados por distancia.
    /// Responde "¿en qué local estoy?" — algo que el reverse-geocoding no puede
    /// para negocios pequeños que no están en OpenStreetMap.
    func fetchNearbySpots(lat: Double, lng: Double, radius: Int = 500) async throws -> [APINearbySpot] {
        let res: APINearbySpotsResponse = try await request(
            path: "/places/nearby?lat=\(lat)&lng=\(lng)&radius=\(radius)"
        )
        dlog("📍 [APIClient] nearbySpots lat=\(lat) lng=\(lng) radius=\(radius)m → \(res.spots.count): \(res.spots.prefix(5).map { "\($0.name)@\($0.distanceMeters.map(String.init) ?? "?")m" }.joined(separator: ", "))")
        return res.spots
    }

    /// Busca en el CATÁLOGO CURADO, acotado a los destinos donde el traveler es
    /// buddy. Con coords, el backend ordena por cercanía — el local donde está
    /// parado sale primero. Distinto de searchPlaces, que consulta OpenStreetMap.
    func searchCuratedSpots(query q: String, lat: Double? = nil, lng: Double? = nil) async throws -> [APINearbySpot] {
        var path = "/places/search?q=\(q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q)"
        if let lat, let lng { path += "&lat=\(lat)&lng=\(lng)" }
        let res: APINearbySpotsResponse = try await request(path: path)
        dlog("🔍 [APIClient] searchCuratedSpots q=\"\(q)\" → \(res.spots.count)")
        return res.spots
    }

    /// Galería de UN local: las visitas documentadas ahí.
    /// - `source=spot` acota a ese sitio — sin eso devolvería las fotos de toda la ciudad.
    /// - `travelerId` acota a una persona: es lo que abre el perfil, donde la
    ///   sección habla de lo que ESA persona recomienda, no de la comunidad.
    func fetchSpotGallery(spotId: String, travelerId: String? = nil, limit: Int = 20) async throws -> APIPlaceGallery {
        var path = "/places/\(spotId)/gallery?source=spot&limit=\(limit)"
        if let travelerId { path += "&traveler_id=\(travelerId)" }
        let gallery: APIPlaceGallery = try await request(path: path)
        dlog("🖼️ [APIClient] spotGallery \(spotId.prefix(8)) traveler=\(travelerId?.prefix(8) ?? "todos") → visitas=\(gallery.visits.count) fotos=\(gallery.totalPhotos)")
        return gallery
    }

    /// Borra UNA foto del memoir. El server valida que seas el dueño del
    /// journey; acá no se chequea nada porque el cliente no es la autoridad.
    /// Borra una foto por la identidad estable de su página.
    ///
    /// La vía por índice sigue existiendo para las filas anteriores a la
    /// migración, que no tienen client_page_id, pero cualquier foto publicada
    /// desde esta versión debe borrarse por acá: el índice se mueve, el id no.
    func deleteJourneyPage(journeyId: String, clientPageId: String) async throws {
        try await requestVoid(path: "/journeys/\(journeyId)/pages/by-client/\(clientPageId)", method: "DELETE")
        dlog("🗑️ [APIClient] deleteJourneyPage journey=\(journeyId.prefix(8)) client=\(clientPageId.prefix(8))")
    }

    func deleteJourneyPage(journeyId: String, pageIndex: Int) async throws {
        try await requestVoid(path: "/journeys/\(journeyId)/pages/\(pageIndex)", method: "DELETE")
        dlog("🗑️ [APIClient] deleteJourneyPage journey=\(journeyId.prefix(8)) page=\(pageIndex)")
    }

    /// Categorías del catálogo, para clasificar un lugar al proponerlo.
    func fetchSpotCategories() async throws -> [APISpotCategory] {
        let res: APISpotCategoriesResponse = try await request(path: "/places/categories")
        return res.categories
    }

    /// Propone un lugar que aún no está en el catálogo. Nace como `pending`:
    /// el buddy ya puede documentarlo, pero no sale en mapa/guía hasta que se
    /// apruebe en el admin.
    func proposeSpot(name: String, lat: Double, lng: Double, categoryId: String? = nil) async throws -> APISpotRef {
        var body: [String: Any] = ["name": name, "lat": lat, "lng": lng]
        if let categoryId { body["category_id"] = categoryId }
        let spot: APISpotRef = try await request(path: "/places/propose", method: "POST", body: body)
        dlog("📍 [APIClient] proposeSpot name=\"\(name)\" categoria=\(categoryId ?? "ninguna") → id=\(spot.id) status=\(spot.status ?? "nil")")
        return spot
    }

    /// Garantiza que exista un Trip para el destino dado — reusa uno activo/en
    /// planificación o lo crea automáticamente. El Trip deja de ser una tarea
    /// del usuario: pedir ayuda nunca exige crearlo a mano.
    /// Reusa fetchUserJourneys / createJourney / updateJourneyStatus.
    /// Resuelve o crea un Place geográfico a partir de coordenadas GPS.
    func resolvePlace(lat: Double, lng: Double) async throws -> APIResolvedPlace {
        dlog("📍 [APIClient] resolvePlace lat=\(lat) lng=\(lng)")
        return try await request(path: "/places/resolve", method: "POST", body: ["lat": lat, "lng": lng])
    }

    /// Garantiza que exista un Journey para el place dado (sin destination).
    /// Usado en el flujo GPS-only / pioneer donde no hay destino registrado.
    func ensureActiveTripForGPS(lat: Double, lng: Double) async throws -> APIJourney {
        let place = try await resolvePlace(lat: lat, lng: lng)
        let journeys: [APIJourney] = (try? await fetchTravelerJourneys()) ?? []
        if let existing = journeys.first(where: {
            $0.placeId == place.id && ["active", "planning"].contains($0.status)
        }) {
            if existing.status != "active" {
                try? await updateJourneyStatus(journeyId: existing.id, status: "active")
            }
            dlog("📍 [APIClient] ensureActiveTripForGPS — reusing journey=\(existing.id) place=\(place.id)")
            return existing
        }
        let created = try await createJourney(placeId: place.id, lat: lat, lng: lng)
        try? await updateJourneyStatus(journeyId: created.id, status: "active")
        dlog("📍 [APIClient] ensureActiveTripForGPS — created journey=\(created.id) place=\(place.id)")
        return created
    }

    /// Crea una solicitud de ayuda solo con journey_id, sin destination_id.
    /// Usado en el flujo GPS-only (pioneer) donde no hay destino registrado.
    func createHelpRequestForJourney(journeyId: String, category: String, description: String?) async throws -> APIHelpRequest {
        var body: [String: Any] = ["journey_id": journeyId, "category": category]
        if let description { body["description"] = description }
        dlog("📍 [APIClient] createHelpRequestForJourney journey_id=\(journeyId) category=\(category)")
        return try await request(path: "/matching/request", method: "POST", body: body)
    }

    func ensureActiveTrip(destinationId: String) async throws -> APIJourney {
        // Always use the Traveler-first path — backend resolves owner from JWT.
        let journeys: [APIJourney] = (try? await fetchTravelerJourneys()) ?? []

        if let existing = journeys.first(where: {
            ($0.destination?.id ?? $0.destinationId) == destinationId
                && ["active", "planning"].contains($0.status)
        }) {
            if existing.status != "active" {
                try? await updateJourneyStatus(journeyId: existing.id, status: "active")
            }
            return existing
        }

        let created = try await createJourney(destinationId: destinationId, title: nil, arrivalAt: nil)
        try? await updateJourneyStatus(journeyId: created.id, status: "active")
        return created
    }

    func updateJourney(journeyId: String, arrivalAt: Date? = nil, knowsHowToGet: Bool? = nil, hasLodging: Bool? = nil) async throws -> APIJourney {
        var body: [String: Any] = [:]
        if let arrivalAt { body["arrival_at"] = ISO8601DateFormatter().string(from: arrivalAt) }
        if let knowsHowToGet { body["knows_how_to_get"] = knowsHowToGet }
        if let hasLodging { body["has_lodging"] = hasLodging }
        return try await request(path: "/journeys/\(journeyId)", method: "PATCH", body: body)
    }

    func cancelJourney(journeyId: String) async throws {
        try await requestVoid(path: "/journeys/\(journeyId)", method: "DELETE")
    }

    func fetchPublicJourneys(limit: Int = 20) async throws -> [APIJourney] {
        try await request(path: "/journeys?limit=\(limit)", method: "GET")
    }

    /// Feed "Historias de viajeros" con cursor pagination + ranking servidor.
    // MARK: Me gusta y Guardar (Keyla, 29 Nov 2026, buddy-core migración 042)
    struct TripReactionState: Decodable { let likesCount: Int; let likedByMe: Bool; let savedByMe: Bool }

    /// kind: "like" o "save". PUT marca, DELETE quita; repetir no cambia nada.
    func setTripReaction(tripId: String, kind: String, on: Bool) async throws -> TripReactionState {
        try await request(path: "/trips/\(tripId)/\(kind)", method: on ? "PUT" : "DELETE", body: on ? [:] : nil)
    }

    /// Yo · Guardados (Keyla, 1 Dic 2026): trips guardados en Comunidad.
    func fetchSavedTrips() async throws -> [APIJourney] {
        struct R: Decodable { let items: [APIJourney] }
        let r: R = try await request(path: "/trips/saved?limit=30")
        return r.items
    }

    /// Productos y servicios guardados (migración 049).
    func fetchSavedProducts() async throws -> [SavedProduct] {
        struct R: Decodable { let items: [SavedProduct] }
        let r: R = try await request(path: "/places/saved-products?limit=30")
        return r.items
    }

    func setProductSaved(_ p: SavedProduct, saved: Bool) async throws {
        struct Ok: Decodable { let saved: Bool }
        let id = p.productId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? p.productId
        var body: [String: Any] = ["name": p.name]
        if let v = p.spotId { body["spotId"] = v }
        if let v = p.price { body["price"] = v }
        if let v = p.imageUrl { body["imageUrl"] = v }
        if let v = p.businessName { body["businessName"] = v }
        let _: Ok = try await request(path: "/places/products/\(id)/save", method: saved ? "PUT" : "DELETE", body: saved ? body : nil)
    }

    /// Yo · Guardados: lugares guardados con «Guardar» (GET /places/saved).
    func fetchSavedPlaces() async throws -> [APIPlaceCard] {
        let r: APIPlaceCardsResponse = try await request(path: "/places/saved?limit=30")
        return r.items
    }

    func fetchStories(destinationId: String?, lat: Double?, lng: Double?,
                      cursor: String?, limit: Int = 10) async throws -> FeedPage {
        var q = "limit=\(limit)"
        if let d = destinationId { q += "&destination_id=\(d)" }
        if let lat, let lng { q += "&lat=\(lat)&lng=\(lng)" }
        if let c = cursor, let enc = c.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            q += "&cursor=\(enc)"
        }
        return try await request(path: "/feed/stories?\(q)")
    }

    func updateJourneyStatus(journeyId: String, status: String) async throws {
        try await requestVoid(path: "/journeys/\(journeyId)", method: "PATCH", body: ["status": status])
    }

    func publishJourney(journeyId: String, tripId: String?, pages: [CollagePage]) async throws {
        do {
            try await publishJourneyNow(journeyId: journeyId, tripId: tripId, pages: pages)
            await UploadStatus.shared.finished()
        } catch {
            await UploadStatus.shared.failed { [weak self] in
                try? await self?.publishJourney(journeyId: journeyId, tripId: tripId, pages: pages)
            }
            throw error
        }
    }

    private func publishJourneyNow(journeyId: String, tripId: String?, pages: [CollagePage]) async throws {
        try await uploadAndSavePages(journeyId: journeyId, pages: pages)
        try await requestVoid(
            path: "/journeys/\(journeyId)",
            method: "PATCH",
            body: ["status": "completed", "is_public": true] as [String: Any]
        )
        // El trip padre también debe ser público para aparecer en el feed
        if let tripId {
            try await requestVoid(
                path: "/trips/\(tripId)",
                method: "PATCH",
                body: ["status": "completed", "is_public": true] as [String: Any]
            )
        }
    }

    /// Sube las portadas de un journey y guarda sus URLs (sin tocar el status).
    /// Reutilizable para publicar journey por journey dentro de un trip.
    // Sube las miniaturas del memoir a través de buddy-core (service_role),
    // evitando el RLS de Supabase Storage que rechaza tokens anon.
    private func uploadAndSavePages(journeyId: String, pages: [CollagePage]) async throws {
        dlog("⬆️ [uploadAndSavePages] journeyId=\(journeyId) pages.count=\(pages.count)")

        // Recolectar los JPEG de cada página antes de armar el multipart
        var parts: [(index: Int, clientPageId: String, data: Data)] = []
        for (index, page) in pages.enumerated() {
            dlog("⬆️ [uploadAndSavePages] page[\(index)] id=\(page.id) thumbFile=\(page.thumbnailFileName ?? "NIL")")
            guard let filename = page.thumbnailFileName else {
                dlog("⬆️ [uploadAndSavePages] page[\(index)] SKIP — thumbnailFileName is nil")
                continue
            }
            guard let image = MemoirPersistence.shared.loadThumbnail(filename, journeyId: journeyId) else {
                dlog("⬆️ [uploadAndSavePages] page[\(index)] SKIP — loadThumbnail returned nil for file=\(filename)")
                continue
            }
            guard let data = image.jpegData(compressionQuality: 0.7) else {
                dlog("⬆️ [uploadAndSavePages] page[\(index)] SKIP — jpegData failed")
                continue
            }
            dlog("⬆️ [uploadAndSavePages] page[\(index)] queued \(data.count) bytes")
            parts.append((index: index, clientPageId: page.id.uuidString, data: data))
        }

        guard !parts.isEmpty else {
            dlog("⬆️ [uploadAndSavePages] no valid pages — skipping upload")
            return
        }

        // Una foto por envío, con hasta 3 intentos (Keyla, 25 Nov 2026). El servidor
        // guarda por client_page_id, así que reintentar nunca duplica una foto.
        await UploadStatus.shared.start(total: parts.count)
        for (n, part) in parts.enumerated() {
            await UploadStatus.shared.progress(current: n + 1)
            var attempt = 0
            while true {
                attempt += 1
                do {
                    try await uploadOnePage(journeyId: journeyId, part: part)
                    break
                } catch {
                    dlog("⬆️ [uploadAndSavePages] page[\(part.index)] intento \(attempt) falló: \(error)")
                    if attempt >= 3 { throw error }
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000)
                }
            }
        }
        dlog("⬆️ [uploadAndSavePages] SUCCESS — \(parts.count) page(s) stored")
    }

    private func uploadOnePage(journeyId: String, part: (index: Int, clientPageId: String, data: Data)) async throws {
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"page_\(part.index)\"; filename=\"page_\(part.index).jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(part.data)
        body.append("\r\n".data(using: .utf8)!)
        // El id de la página viaja al lado de su archivo: el servidor actualiza
        // esa fila en su sitio (upsert por client_page_id).
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"client_page_id_\(part.index)\"\r\n\r\n".data(using: .utf8)!)
        body.append(part.clientPageId.data(using: .utf8)!)
        body.append("\r\n".data(using: .utf8)!)
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        let url = URL(string: "\(baseURL)/journeys/\(journeyId)/pages/upload")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(Session.token ?? anonKey)", forHTTPHeaderField: "Authorization")

        dlog("⬆️ [uploadOnePage] page[\(part.index)] \(body.count) bytes")
        let (respData, response) = try await APIClient.uploadSession.upload(for: req, from: body)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(statusCode) else {
            throw APIError.server(statusCode, String(data: respData, encoding: .utf8) ?? "")
        }
    }

    // MARK: - Trip (contenedor de varios lugares = una publicación)

    /// Publica el VIAJE completo: sube las portadas de cada lugar y cierra el
    /// trip → todos sus journeys quedan completados como UNA sola historia.
    func publishTrip(tripId: String, places: [(journeyId: String, pages: [CollagePage])]) async throws {
        do {
            try await publishTripNow(tripId: tripId, places: places)
            await UploadStatus.shared.finished()
        } catch {
            await UploadStatus.shared.failed { [weak self] in
                try? await self?.publishTrip(tripId: tripId, places: places)
            }
            throw error
        }
    }

    private func publishTripNow(tripId: String, places: [(journeyId: String, pages: [CollagePage])]) async throws {
        for place in places {
            try await uploadAndSavePages(journeyId: place.journeyId, pages: place.pages)
        }
        try await requestVoid(
            path: "/trips/\(tripId)",
            method: "PATCH",
            body: ["status": "completed", "is_public": true] as [String: Any]
        )
    }

    /// Elimina el viaje completo: borra el trip, sus lugares (journeys) y cierra
    /// los apoyos (match) en curso.
    func cancelTrip(tripId: String) async throws {
        try await requestVoid(path: "/trips/\(tripId)", method: "DELETE")
    }

    func fetchJourneyPages(journeyId: String) async throws -> [APIJourneyPage] {
        try await request(path: "/journeys/\(journeyId)/pages", method: "GET")
    }

    // MARK: – Avatar

    /// Upload a traveler avatar via buddy-core.
    /// The backend owns all Storage interaction — this method knows nothing about
    /// buckets, paths, RLS, or service-role keys.
    func uploadAvatar(imageData: Data) async throws -> String {
        let boundary = "BuddyBoundary.\(UUID().uuidString)"
        var body = Data()
        body.appendMultipart(boundary: boundary, name: "avatar",
                             filename: "avatar.jpg", mime: "image/jpeg", data: imageData)
        body.append("--\(boundary)--\r\n")

        let token = TravelerService.shared.token ?? anonKey
        guard let url = URL(string: baseURL + "/users/me/avatar") else { throw APIError.invalidURL }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = body

        dlog("🖼️ [APIClient] POST /users/me/avatar (\(imageData.count / 1024) KB)…")
        let (data, response) = try await APIClient.session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw APIError.unknown }

        guard (200..<300).contains(http.statusCode) else {
            let preview = String(data: data.prefix(200), encoding: .utf8) ?? ""
            dlog("❌ [APIClient] POST /users/me/avatar → \(http.statusCode): \(preview)")
            let msg = (try? JSONDecoder().decode(APIErrorResponse.self, from: data))?.error
            throw APIError.server(http.statusCode, msg ?? "Upload failed")
        }

        struct AvatarResponse: Decodable { let avatarUrl: String }
        do {
            let resp = try JSONDecoder.buddy.decode(AvatarResponse.self, from: data)
            dlog("🖼️ [APIClient] ✅ avatar uploaded → \(resp.avatarUrl.suffix(50))")
            return resp.avatarUrl
        } catch {
            dlog("❌ [APIClient] decode AvatarResponse: \(error)\nraw: \(String(data: data.prefix(300), encoding: .utf8) ?? "")")
            throw error
        }
    }

    // MARK: – Storage (memoir photos only — pending migration to backend)
    // TODO: route memoir photo uploads through buddy-core, same as avatars.
    // Until then this method remains here for uploadAndSavePages().

    private func uploadToStorage(bucket: String, path: String, data: Data) async throws -> String {
        let token = AuthService.shared.accessToken ?? anonKey
        let urlStr = "\(supabaseURL)/storage/v1/object/\(bucket)/\(path)"
        guard let url = URL(string: urlStr) else { throw APIError.unknown }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        req.setValue("true", forHTTPHeaderField: "x-upsert")
        req.httpBody = data
        let (body, response) = try await APIClient.session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw APIError.unknown }
        let ok = (200..<300).contains(http.statusCode)
        if !ok {
            dlog("❌ [Storage] \(http.statusCode) \(bucket)/\(path) — \(String(data: body.prefix(200), encoding: .utf8) ?? "")")
            throw APIError.server(http.statusCode, "Storage upload failed")
        }
        return "\(supabaseURL)/storage/v1/object/public/\(bucket)/\(path)"
    }

    func collectPlace(journeyId: String, placeId: String) async throws -> APIJourneyPlace {
        try await request(
            path: "/journeys/\(journeyId)/collect",
            method: "POST",
            body: ["place_id": placeId]
        )
    }

    func likeJourney(journeyId: String) async throws {
        // Backend derives identity from the JWT — no body param needed.
        let _: EmptyResponse = try await request(
            path: "/journeys/\(journeyId)/like",
            method: "POST",
            body: [:]
        )
    }

    // MARK: – Users

    func fetchUser(id: String) async throws -> APIUser {
        try await request(path: "/users/\(id)")
    }

    /// Perfil del usuario autenticado — resuelve la identidad desde el JWT.
    /// Válido para Traveler JWT y Supabase JWT. Usar siempre en lugar de
    /// fetchUser(id:) cuando el id puede ser un auth_user_id.
    func fetchCurrentUser() async throws -> APIUser {
        try await request(path: "/users/me")
    }

    func fetchBuddyMe() async throws -> APIBuddyMe {
        try await request(path: "/buddy/me")
    }

    /// El usuario se convierte en buddy (crea su perfil en verificación).
    func becomeBuddy() async throws -> APIBuddyMe {
        try await request(path: "/buddy/me", method: "POST", body: [:])
    }

    /// Actualiza preferencias del buddy.
    /// La cobertura se declara como BuddyCoverageInput — el backend resuelve coordenadas y destino.
    func updateBuddyMe(specialties: [String]? = nil,
                       coverage: BuddyCoverageInput? = nil,
                       placeIds: [String]? = nil,
                       isAvailable: Bool? = nil) async throws -> APIBuddyMe {
        var body: [String: Any] = [:]
        if let specialties { body["specialties"]  = specialties }
        if let placeIds    { body["place_ids"]    = placeIds }
        if let isAvailable { body["is_available"] = isAvailable }
        if let coverage {
            var c: [String: Any] = ["city": coverage.city, "countryCode": coverage.countryCode]
            if let did = coverage.destinationId { c["destinationId"] = did }
            if let lat = coverage.latitude      { c["lat"] = lat }
            if let lng = coverage.longitude     { c["lng"] = lng }
            body["coverage"] = c
        }
        dlog("🤝 [APIClient] updateBuddyMe coverage=\(coverage?.city ?? "nil") placeIds=\(placeIds ?? [])")
        return try await request(path: "/buddy/me", method: "PATCH", body: body)
    }

    func fetchGeoPlace(id: String) async throws -> APIPlaceRef {
        dlog("📍 [APIClient] fetchGeoPlace id=\(id.prefix(8))")
        return try await request(path: "/places/geo/\(id)")
    }

    func fetchUserStickers(travelerId: String) async throws -> [APIUserSticker] {
        try await request(path: "/users/\(travelerId)/stickers")
    }

    struct StickerUnlockResponse: Decodable {
        let ok: Bool
        let alreadyUnlocked: Bool
        let sticker: APIStickerCatalog
    }

    func unlockStickerByQR(stickerId: String) async throws -> StickerUnlockResponse {
        try await request(path: "/stickers/\(stickerId)/unlock", method: "POST")
    }

    func fetchUserJourneys(travelerId: String) async throws -> [APIJourney] {
        try await request(path: "/users/\(travelerId)/journeys")
    }

    /// Journeys del Traveler actual (guest o verified) — no requiere userId,
    /// el backend lo resuelve desde el traveler_id en el JWT.
    func fetchTravelerJourneys(
        file: String = #fileID, line: Int = #line,
        rawSink: (@Sendable (Data) -> Void)? = nil
    ) async throws -> [APIJourney] {
        dlog("🧭 [origen] journeys ← \(file):\(line)")
        return try await request(path: "/travelers/me/journeys", rawSink: rawSink)
    }

    /// Publicaciones del perfil AGRUPADAS por viaje (una por trip, con momentos
    /// y lugares agregados). Devuelve una página cursor-based (max 12 por página).
    func fetchUserTrips(travelerId: String, cursor: String? = nil, limit: Int? = nil) async throws -> FeedPage {
        var path = "/users/\(travelerId)/trips"
        var q: [String] = []
        if let cursor, let encoded = cursor.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            q.append("cursor=\(encoded)")
        }
        if let limit { q.append("limit=\(limit)") }
        if !q.isEmpty { path += "?" + q.joined(separator: "&") }
        return try await request(path: path)
    }

    /// Recorta URLs de cover a "<carpeta>/<archivo>?query" para que quepan en el
    /// log: lo único que interesa al diagnosticar staleness es qué página es y
    /// si trae token de versión.
    static func shortCovers(_ urls: [String]?) -> [String] {
        (urls ?? []).map { u in
            guard let c = URLComponents(string: u) else { return u }
            return c.path.split(separator: "/").suffix(2).joined(separator: "/") + (c.query.map { "?\($0)" } ?? " «sin ?v=»")
        }
    }

    /// Lugares que este buddy recomienda, agrupados por lugar — sección propia
    /// del perfil, aparte de sus viajes: son aportes al catálogo, no viajes suyos.
    func fetchUserShares(travelerId: String, limit: Int = 12) async throws -> [APIPlaceCard] {
        let res: APIPlaceCardsResponse = try await request(path: "/users/\(travelerId)/shares?limit=\(limit)")
        dlog("👤 [APIClient] userShares → \(res.items.count): \(res.items.map { "\($0.name)(\($0.photoCount)f)" }.joined(separator: ", "))")
        for item in res.items.prefix(3) {
            dlog("👤 [APIClient]   \(item.name) covers=\(APIClient.shortCovers(item.coverUrls))")
        }
        return res.items
    }

    /// Lugares de por aquí que la comunidad ya documentó. El item es el LUGAR
    /// (con sus fotos y sus buddies), no una foto suelta.
    func fetchPlaceCards(lat: Double?, lng: Double?, limit: Int = 12) async throws -> [APIPlaceCard] {
        var path = "/feed/place-shares?limit=\(limit)"
        if let lat, let lng { path += "&lat=\(lat)&lng=\(lng)" }
        let res: APIPlaceCardsResponse = try await request(path: path)

        // Orden RECIBIDO con la distancia de cada spot al viajero. El carrusel
        // pinta esta lista tal cual, así que si arriba aparece un sitio que no
        // es el más cercano, se ve aquí — y se ve también si el que falta
        // simplemente no vino en la respuesta.
        let conDistancia = res.items.enumerated().map { (idx, item) -> String in
            guard let lat, let lng, let plat = item.lat, let plng = item.lng else {
                return "\(idx):\(item.name)(sin coords)"
            }
            let metros = CLLocation(latitude: lat, longitude: lng)
                .distance(from: CLLocation(latitude: plat, longitude: plng))
            let d = metros < 1000 ? "\(Int(metros))m" : String(format: "%.1fkm", metros / 1000)
            return "\(idx):\(item.name)(\(d)/\(item.photoCount)f/\(item.buddyCount)b)"
        }
        dlog("🌍 [APIClient] placeCards desde \(lat.map { String(format: "%.4f", $0) } ?? "nil"),\(lng.map { String(format: "%.4f", $0) } ?? "nil") → \(res.items.count): \(conDistancia.joined(separator: " · "))")

        // ¿El primero es el más cercano? Es LA pregunta cuando el carrusel
        // muestra arriba un sitio que no es donde estás.
        let distancias: [(String, Double)] = res.items.compactMap { item in
            guard let lat, let lng, let plat = item.lat, let plng = item.lng else { return nil }
            return (item.name, CLLocation(latitude: lat, longitude: lng)
                .distance(from: CLLocation(latitude: plat, longitude: plng)))
        }
        if let masCerca = distancias.min(by: { $0.1 < $1.1 }), let primero = res.items.first {
            let ordenado = zip(distancias, distancias.dropFirst()).allSatisfy { $0.1 <= $1.1 }
            dlog("🌍 [APIClient] placeCards ¿ordenado por distancia?=\(ordenado ? "sí" : "NO") — primero=\"\(primero.name)\" pero el más cercano es \"\(masCerca.0)\" a \(Int(masCerca.1))m")
        }
        // El conteo no alcanza para diagnosticar staleness: lo que decide qué se
        // ve son estas URLs. Interesa si traen ?v= —o sea si el backend con el
        // token está desplegado— y si la borrada sigue en la lista.
        for item in res.items.prefix(3) {
            dlog("🌍 [APIClient]   \(item.name) covers=\(APIClient.shortCovers(item.coverUrls))")
        }
        // Autor POR FOTO. Si un lugar con fotos de varias personas sale con un
        // solo nombre repetido, o coverPhotos llega vacío, aquí se ve de qué
        // capa viene el problema.
        for item in res.items.prefix(3) {
            let autores = item.coverPhotos?.map { $0.authorName ?? "sin autor" } ?? []
            dlog("🌍 [APIClient]   \(item.name) autores por foto=\(autores.isEmpty ? "sin coverPhotos (respaldo: \(item.coverAuthorName ?? "nil"))" : autores.joined(separator: " · "))")
        }
        return res.items
    }

    func updateUserBio(travelerId: String, bio: String) async throws {
        try await requestVoid(path: "/users/\(travelerId)", method: "PATCH", body: ["bio": bio])
    }

    func deleteAccount() async throws {
        try await requestVoid(path: "/users/me", method: "DELETE")
    }

    func reportUser(reportedUserId: String, reason: String, details: String? = nil, matchId: String? = nil) async throws {
        var body: [String: Any] = ["reported_user_id": reportedUserId, "reason": reason]
        if let d = details  { body["details"]  = d }
        if let m = matchId  { body["match_id"] = m }
        try await requestVoid(path: "/users/report", method: "POST", body: body)
    }

    // MARK: – Generic helpers (for services like PushService)

    func post(path: String, body: [String: Any]) async throws -> [String: Any] {
        struct AnyResponse: Decodable {}
        _ = try? await requestVoid(path: path, method: "POST", body: body)
        return [:]
    }

    func delete(path: String, body: [String: Any]? = nil) async throws {
        try await requestVoid(path: path, method: "DELETE", body: body)
    }

    // MARK: – Matching

    // Ownership is derived from the Traveler JWT by the backend — never passed in the body.
    /// `lat/lng`: el punto consultado. Con él el backend busca buddies que
    /// CUBREN ese punto; sin él, deriva la ubicación del journey o destino.
    func createHelpRequest(destinationId: String, journeyId: String? = nil, category: String, description: String?, arrivalAt: Date?, lat: Double? = nil, lng: Double? = nil) async throws -> APIHelpRequest {
        var body: [String: Any] = [
            "destination_id": destinationId,
            "category": category
        ]
        if let lat, let lng { body["lat"] = lat; body["lng"] = lng }
        if let journeyId    { body["journey_id"]  = journeyId }
        if let description  { body["description"] = description }
        if let arrivalAt    { body["arrival_at"]  = ISO8601DateFormatter().string(from: arrivalAt) }
        return try await request(path: "/matching/request", method: "POST", body: body)
    }

    /// La solicitud activa DEL PROPIO viajero, o nil. Hay como mucho una
    /// (el backend lo impone). No usar fetchOpenRequests para esto: esa es la
    /// lista del buddy y EXCLUYE las solicitudes de quien pregunta.
    func fetchMyRequest() async throws -> APIHelpRequest? {
        try await request(path: "/matching/my-request")
    }

    func fetchOpenRequests(destinationId: String) async throws -> [APIHelpRequest] {
        try await request(path: "/matching/requests/\(destinationId)")
    }

    /// "Solicitudes de ayuda" — solicitudes dentro de la cobertura del buddy,
    /// incluida su propia oferta oficial (isPriorityForMe=true) y las que
    /// aún están en ventana de exclusividad de otro buddy (isCommunityUnlocked=false).
    func fetchAvailableHelp() async throws -> [APIHelpRequest] {
        try await request(path: "/matching/requests/for-buddy")
    }

    /// Cancela la solicitud de ayuda (is_active=false) → deja de mostrarse a buddies
    func cancelHelpRequest(requestId: String) async throws {
        try await requestVoid(path: "/matching/request/\(requestId)", method: "DELETE")
    }

    /// Estado actual del matching para una solicitud.
    /// Dispara la escalación lazy en el backend si el candidato actual expiró.
    func fetchMatchingStatus(requestId: String) async throws -> APIMatchingStatus {
        try await request(path: "/matching/status/\(requestId)")
    }

    /// Ayudas recién completadas en un destino (comunidad viva)
    /// Pulso global de la red — fallback de "Comunidad viva" cuando el
    /// destino del usuario no tiene actividad propia.
    func fetchCommunityPulse() async throws -> [APIPulseItem] {
        let resp: APIPulseResponse = try await request(path: "/community/pulse")
        dlog("🌐 [APIClient] community/pulse → \(resp.items.count) items")
        return resp.items
    }

    /// Ayudas recientes cerca de un punto, sin importar el destino.
    func fetchRecentHelpNearby(lat: Double, lng: Double, radiusKm: Double = 15) async throws -> [APIRecentHelp] {
        let path = "/matching/recent-help-nearby?lat=\(String(format: "%.5f", lat))&lng=\(String(format: "%.5f", lng))&radius_km=\(Int(radiusKm))"
        let result: [APIRecentHelp] = try await request(path: path)
        dlog("🌐 [APIClient] recent-help-nearby → \(result.count) records")
        return result
    }

    func fetchRecentHelp(destinationId: String) async throws -> [APIRecentHelp] {
        let path = "/matching/recent-help/\(destinationId)"
        dlog("🌐 [APIClient] GET \(baseURL)\(path)")
        let result: [APIRecentHelp] = try await request(path: path)
        dlog("🌐 [APIClient] recent-help → \(result.count) records: \(result.map { $0.id })")
        return result
    }

    func fetchBuddyCount(destinationId: String, lat: Double? = nil, lng: Double? = nil) async throws -> Int {
        struct CountResponse: Decodable { let count: Int }
        let punto = (lat != nil && lng != nil) ? String(format: "?lat=%.5f&lng=%.5f", lat!, lng!) : ""
        let resp: CountResponse = try await request(path: "/matching/available/\(destinationId)\(punto)")
        dlog("🤝 [fetchBuddyCount] destId=\(destinationId.prefix(8)) → count=\(resp.count)")
        return resp.count
    }

    /// Solicitudes sin buddy en los últimos 30 días para un destino — señal de
    /// demanda sin cubrir, usada para invitar a viajeros a ser buddy en su zona.
    func fetchUnattendedCount(destinationId: String) async throws -> Int {
        struct CountResponse: Decodable { let count: Int }
        let resp: CountResponse = try await request(path: "/matching/unattended/\(destinationId)")
        dlog("🤝 [fetchUnattendedCount] destId=\(destinationId.prefix(8)) → count=\(resp.count)")
        return resp.count
    }

    func resolveLocation(lat: Double, lng: Double) async throws -> APILocationResolution? {
        do {
            let result: APILocationResolution = try await request(
                path: "/location/resolve",
                method: "POST",
                body: ["lat": lat, "lng": lng]
            )
            dlog("🌍 [resolveLocation] lat=\(String(format: "%.4f", lat)) lng=\(String(format: "%.4f", lng)) → \(result.destinationName) (\(result.matchedBy))")
            return result
        } catch APIError.noContent {
            // 204 = el punto no cae en ningún destino conocido. Normal y
            // esperado (p. ej. viajando por una zona sin cobertura todavía).
            dlog("🌍 [resolveLocation] sin match para ese punto")
            return nil
        } catch {
            throw error
        }
    }

    // buddy_id is derived from the Traveler JWT by the backend — not accepted from the body.
    func acceptRequest(requestId: String) async throws -> APIMatch {
        try await request(
            path: "/matching/match",
            method: "POST",
            body: ["request_id": requestId]
        )
    }

    func updateMatchStatus(matchId: String, status: String) async throws -> APIMatch {
        try await request(
            path: "/matching/match/\(matchId)",
            method: "PATCH",
            body: ["status": status]
        )
    }

    // No path parameter — backend resolves ownership from the JWT.
    /// El origen va en el log porque estas dos llamadas se repitieron decenas
    /// de veces en un arranque y no había forma de saber quién las pedía.
    func fetchMatches(file: String = #fileID, line: Int = #line) async throws -> [APIMatch] {
        dlog("🧭 [origen] matches ← \(file):\(line)")
        return try await request(path: "/matching/matches")
    }

    func fetchMyOffers() async throws -> [APIBuddyOffer] {
        try await request(path: "/matching/my-offers")
    }

    func declineBuddyOffer(requestId: String) async throws {
        // Backend derives buddy_id from the JWT — no body param needed.
        try await requestVoid(
            path: "/matching/decline",
            method: "POST",
            body: ["request_id": requestId]
        )
    }

    /// Envía la encuesta de cierre (feeling + presión comercial) al motor de reputación.
    func submitFeedback(matchId: String, feeling: String, commercialPressure: String) async throws {
        try await requestVoid(
            path: "/matching/feedback",
            method: "POST",
            body: ["match_id": matchId, "feeling": feeling, "commercial_pressure": commercialPressure]
        )
    }

    // MARK: – Messages

    func fetchMessages(matchId: String, limit: Int = 30, before: Date? = nil) async throws -> [APIMessage] {
        var path = "/messages/\(matchId)?limit=\(limit)"
        if let before {
            let iso = ISO8601DateFormatter().string(from: before)
            path += "&before=\(iso.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? iso)"
        }
        return try await request(path: path)
    }

    func sendMessage(matchId: String, content: String, type: String = "text", audioUrl: String? = nil, idempotencyKey: String = "") async throws -> APIMessage {
        // Backend derives sender_id from the JWT — never from the body.
        var body: [String: Any] = ["content": content, "type": type]
        if let audioUrl { body["audio_url"] = audioUrl }
        if !idempotencyKey.isEmpty { body["idempotency_key"] = idempotencyKey }
        return try await request(path: "/messages/\(matchId)", method: "POST", body: body)
    }

    struct HelpRequestInfo: Decodable {
        let destinationId: String?
        let category: String?
    }
    func fetchHelpRequestInfo(requestId: String) async throws -> HelpRequestInfo {
        try await request(path: "/matching/request-info/\(requestId)")
    }

    func uploadChatImage(matchId: String, imageData: Data, clientMessageId: String) async throws -> APIMessage {
        let boundary = "BuddyBoundary.\(UUID().uuidString)"
        var body = Data()
        // client_message_id enables deterministic storage path on the backend.
        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"client_message_id\"\r\n\r\n")
        body.append(clientMessageId)
        body.append("\r\n")
        body.appendMultipart(boundary: boundary, name: "image",
                             filename: "photo.jpg", mime: "image/jpeg", data: imageData)
        body.append("--\(boundary)--\r\n")

        let token = TravelerService.shared.token ?? anonKey
        guard let url = URL(string: baseURL + "/messages/\(matchId)/image") else { throw APIError.invalidURL }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = body

        dlog("🖼️ [APIClient] POST /messages/\(matchId)/image — \(imageData.count / 1024) KB")
        let (data, response) = try await APIClient.session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw APIError.unknown }
        dlog("🖼️ [APIClient] /messages/\(matchId)/image → HTTP \(http.statusCode)")
        guard (200..<300).contains(http.statusCode) else {
            let raw = String(data: data.prefix(300), encoding: .utf8) ?? ""
            dlog("❌ [APIClient] image upload failed: \(raw)")
            let msg = (try? JSONDecoder().decode(APIErrorResponse.self, from: data))?.error
            throw APIError.server(http.statusCode, msg ?? "Image upload failed")
        }
        dlog("✅ [APIClient] image upload OK — raw: \(String(data: data.prefix(200), encoding: .utf8) ?? "")")
        return try JSONDecoder.buddy.decode(APIMessage.self, from: data)
    }

    func markMessagesRead(matchId: String) async {
        // Backend derives reader_id from the JWT — no guard, no body param needed.
        guard Session.hasSession else { return }
        try? await requestVoid(path: "/messages/\(matchId)/read", method: "PATCH")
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

private struct APIErrorResponse: Decodable { let error: String; let request_id: String?; let seconds_remaining: Int? }
private struct EmptyResponse: Decodable {}

// MARK: – Multipart form-data helper

private extension Data {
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


// MARK: – Vínculo con fincas (buddy-core /v1/integrations/fincas, ADR-001)
struct FincasLinkAnswer: Decodable {
    struct Link: Decodable { let farmId: String; let businessId: String?; let name: String; let role: String }
    let status: String
    let links: [Link]?
}
extension APIClient {
    func linkFincasBusinesses(firebaseToken: String) async throws -> FincasLinkAnswer {
        try await request(path: "/integrations/fincas/link", method: "POST", body: ["firebaseToken": firebaseToken])
    }

    /// Lugares cuyos productos coinciden con la búsqueda (sin tildes).
    func searchProducts(_ q: String) async throws -> [ProductSearchHit] {
        struct R: Decodable { let results: [ProductSearchHit] }
        let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let r: R = try await request(path: "/integrations/fincas/product-search?q=\(enc)")
        return r.results
    }

    // MARK: Preguntar al negocio (chat viajero ↔ negocio)
    func startBusinessChat(spotId: String) async throws -> BizConversationRef {
        try await request(path: "/integrations/business-chat/start", method: "POST", body: ["spotId": spotId])
    }
    func businessChatMessages(conversationId: String) async throws -> BizThread {
        try await request(path: "/integrations/business-chat/\(conversationId)/messages")
    }
    func sendBusinessChat(conversationId: String, body: String, card: BizCard?) async throws -> BizMessage {
        var payload: [String: Any] = ["body": body]
        if let card { payload["card"] = card.asDictionary }
        return try await request(path: "/integrations/business-chat/\(conversationId)/messages", method: "POST", body: payload)
    }
    /// Motivos que acepta el servidor, con su texto en español.
    static let bizReportReasons: [(code: String, label: String)] = [
        ("spam", "Spam o publicidad"),
        ("harassment", "Acoso o insultos"),
        ("inappropriate_content", "Contenido inapropiado"),
        ("fake_profile", "Negocio o persona falsa"),
        ("safety_concern", "Me preocupa mi seguridad"),
        ("other", "Otro motivo"),
    ]
    func reportBusinessChat(conversationId: String, reason: String) async throws {
        struct R: Decodable { let ok: Bool }
        let _: R = try await request(path: "/integrations/business-chat/\(conversationId)/report", method: "POST", body: ["reason": reason])
    }
    func blockBusinessChat(conversationId: String) async throws {
        struct R: Decodable { let ok: Bool }
        let _: R = try await request(path: "/integrations/business-chat/\(conversationId)/block", method: "POST", body: [:])
    }
    func businessConversations(farmId: String?) async throws -> [BizConversation] {
        struct R: Decodable { let conversations: [BizConversation] }
        let q = farmId.map { "?farmId=\($0)" } ?? ""
        let r: R = try await request(path: "/integrations/business-chat/conversations\(q)")
        return r.conversations
    }

    /// El dueño reclama un lugar de Buddy como sede de su negocio de Apartalo.
    func claimFincasSpot(spotId: String, farmId: String) async throws {
        struct Ok: Decodable { let claimed: Bool? }
        let _: Ok = try await request(path: "/integrations/fincas/spots/\(spotId)/claim", method: "POST", body: ["farmId": farmId])
    }

    func releaseFincasSpot(spotId: String, farmId: String) async throws {
        struct Ok: Decodable { let released: Bool? }
        let _: Ok = try await request(path: "/integrations/fincas/spots/\(spotId)/claim/\(farmId)", method: "DELETE")
    }

    // MARK: Categorías del negocio (principal + hasta 2)

    struct FarmCategories: Decodable { let main: String?; let secondary: [String] }

    struct FarmSpot: Decodable { let id: String; let name: String; let lat: Double; let lng: Double; let noPlace: Bool? }
    private struct FarmSpotsResponse: Decodable { let spots: [FarmSpot] }
    /// Los lugares del negocio en el servidor: la misma lista en todos los teléfonos.
    func fetchFarmSpots(farmId: String) async throws -> [FarmSpot] {
        let r: FarmSpotsResponse = try await request(path: "/integrations/fincas/farms/\(farmId)/spots")
        return r.spots
    }

    func fetchFarmCategories(farmId: String) async throws -> FarmCategories {
        try await request(path: "/integrations/fincas/farms/\(farmId)/categories")
    }

    func setFarmCategories(farmId: String, main: String, secondary: [String]) async throws {
        struct Ok: Decodable { let main: String? }
        let _: Ok = try await request(path: "/integrations/fincas/farms/\(farmId)/categories", method: "PUT",
                                      body: ["main": main, "secondary": secondary])
    }

    // MARK: Perfil del negocio y horario por sede (servidor, 26 Nov 2026)

    struct FarmProfile: Decodable {
        let about: String?; let contact: String?; let hours: [String: [DayHours]]?
        // Migración 043 (1 Dic 2026)
        var paymentMethods: [String]? = nil
        var tags: [String]? = nil
        var attendantName: String? = nil
        var attendantNote: String? = nil
    }
    /// Público: lo que muestra la pestaña Información. Nunca trae el WhatsApp.
    struct SpotInfo: Decodable, Equatable {
        let about: String?; let hours: [DayHours]?
        var paymentMethods: [String]? = nil
        var tags: [String]? = nil
        var attendant: Attendant? = nil
        var savedByMe: Bool? = nil
        struct Attendant: Decodable, Equatable { let name: String?; let note: String?; let replyTime: String? }
    }

    /// Formas de pago, etiquetas y quién atiende (Mi negocio, 1 Dic 2026). Solo los campos enviados cambian.
    func saveFarmDetails(farmId: String, paymentMethods: [String], tags: [String],
                         attendantName: String?, attendantNote: String?) async throws {
        struct Ok: Decodable { let tags: [String]? }
        let _: Ok = try await request(path: "/integrations/fincas/farms/\(farmId)/profile", method: "PUT",
                                      body: ["payment_methods": paymentMethods, "tags": tags,
                                             "attendant_name": attendantName ?? NSNull(),
                                             "attendant_note": attendantNote ?? NSNull()])
    }

    /// Ficha completa de un lugar turístico (migración 044). nil si Buddy aún no la llenó.
    struct VisitInfo: Decodable, Equatable {
        struct Step: Decodable, Equatable { let title: String; let detail: String? }
        let entryFee: String?
        let walkMinutes: Int?
        let difficulty: String?
        let bestTime: String?
        let steps: [Step]
        let bring: [String]
        let safetyNote: String?
        let hasSignal: Bool?
        let reviewedAt: String?
        /// Horario de 7 días (migración 045); alwaysOpen = abierto todo el día.
        var hours: [DayHours]? = nil
        var alwaysOpen: Bool? = nil
        var hasFacts: Bool { entryFee != nil || walkMinutes != nil || difficulty != nil || bestTime != nil }
        static func label(difficulty d: String) -> String {
            switch d { case "facil": return "Fácil"; case "moderada": return "Moderada"; case "dificil": return "Difícil"; default: return d.capitalized }
        }
    }

    func fetchVisitInfo(spotId: String) async throws -> VisitInfo? {
        struct R: Decodable { let info: VisitInfo? }
        let r: R = try await request(path: "/places/\(spotId)/visit-info")
        return r.info
    }

    // MARK: Comentarios en trips (migración 047)

    struct TripComment: Decodable, Identifiable, Equatable {
        struct Author: Decodable, Equatable { let id: String; let fullName: String?; let avatarUrl: String? }
        let id: String
        let parentId: String?
        let body: String
        let createdAt: String
        let author: Author
        let isTripAuthor: Bool
        let canDelete: Bool
    }

    func fetchTripComments(tripId: String) async throws -> [TripComment] {
        struct R: Decodable { let items: [TripComment] }
        let r: R = try await request(path: "/trips/\(tripId)/comments")
        return r.items
    }

    func postTripComment(tripId: String, body: String, parentId: String?) async throws {
        struct R: Decodable { let id: String }
        var b: [String: Any] = ["body": body]
        if let parentId { b["parent_id"] = parentId }
        let _: R = try await request(path: "/trips/\(tripId)/comments", method: "POST", body: b)
    }

    func deleteTripComment(id: String) async throws {
        try await requestVoid(path: "/trips/comments/\(id)", method: "DELETE")
    }

    func reportTripComment(id: String, reason: String) async throws {
        struct R: Decodable { let reported: Bool }
        let _: R = try await request(path: "/trips/comments/\(id)/report", method: "POST", body: ["reason": reason])
    }

    func blockTraveler(id: String) async throws {
        struct R: Decodable { let blocked: Bool }
        let _: R = try await request(path: "/trips/block/\(id)", method: "PUT", body: [:])
    }

    // MARK: Seguir a viajeros (migración 046)

    func fetchFollowing() async throws -> [String] {
        try await fetchFollowingAndFollowers().ids
    }

    /// Quién sigo y cuántos me siguen (este número solo se ve en mi perfil).
    func fetchFollowingAndFollowers() async throws -> (ids: [String], followers: Int?) {
        struct R: Decodable { let ids: [String]; var followers: Int? = nil }
        let r: R = try await request(path: "/travelers/me/following")
        return (r.ids, r.followers)
    }

    func setFollow(travelerId: String, on: Bool) async throws {
        struct R: Decodable { let following: Bool }
        let _: R = try await request(path: "/travelers/\(travelerId)/follow", method: on ? "PUT" : "DELETE")
    }

    /// Guardar / quitar un lugar (botón Guardar de la ficha).
    func setSpotSaved(spotId: String, saved: Bool) async throws {
        struct Ok: Decodable { let savedByMe: Bool }
        let _: Ok = try await request(path: "/integrations/fincas/spots/\(spotId)/save", method: saved ? "PUT" : "DELETE")
    }

    func fetchFarmProfile(farmId: String) async throws -> FarmProfile {
        try await request(path: "/integrations/fincas/farms/\(farmId)/profile")
    }

    func saveFarmProfile(farmId: String, about: String?, contact: String?) async throws {
        struct Ok: Decodable { let about: String? }
        let _: Ok = try await request(path: "/integrations/fincas/farms/\(farmId)/profile", method: "PUT",
                                      body: ["about": about ?? NSNull(), "contact": contact ?? NSNull()])
    }

    func saveSpotHours(spotId: String, farmId: String, hours: [DayHours]) async throws {
        struct Ok: Decodable { let hours: [DayHours] }
        let body: [String: Any] = ["farmId": farmId,
                                   "hours": hours.map { ["day": $0.day, "open": $0.open, "from": $0.from, "to": $0.to] }]
        let _: Ok = try await request(path: "/integrations/fincas/spots/\(spotId)/hours", method: "PUT", body: body)
    }

    func fetchSpotInfo(spotId: String) async throws -> SpotInfo {
        try await request(path: "/integrations/fincas/spots/\(spotId)/info")
    }

    // MARK: Negocio sin local físico

    struct AreaSpot: Decodable { let id: String; let name: String; let lat: Double; let lng: Double; let destinationId: String? }

    func createAreaSpot(farmId: String, name: String, destinationIds: [String]) async throws -> AreaSpot {
        struct R: Decodable { let spot: AreaSpot }
        let r: R = try await request(path: "/integrations/fincas/area-spots", method: "POST",
                                     body: ["farmId": farmId, "name": name, "destinationIds": destinationIds])
        return r.spot
    }

    // MARK: Cobertura de entrega por destino ("A domicilio")

    func fetchCoverage(spotId: String) async throws -> [CoverageDestination] {
        struct R: Decodable { let destinations: [CoverageDestination] }
        let r: R = try await request(path: "/integrations/fincas/spots/\(spotId)/coverage")
        return r.destinations
    }

    func setCoverage(spotId: String, farmId: String, destinationIds: [String]) async throws -> [CoverageDestination] {
        struct R: Decodable { let destinations: [CoverageDestination] }
        let r: R = try await request(path: "/integrations/fincas/spots/\(spotId)/coverage", method: "PUT",
                                     body: ["farmId": farmId, "destinationIds": destinationIds])
        return r.destinations
    }

    // MARK: Fotos del dueño (la primera es la portada del lugar en Inicio)

    func fetchOwnerPhotos(spotId: String) async throws -> [OwnerPhoto] {
        struct R: Decodable { let photos: [OwnerPhoto] }
        let r: R = try await request(path: "/integrations/fincas/spots/\(spotId)/photos")
        return r.photos
    }

    func uploadOwnerPhoto(spotId: String, farmId: String, imageData: Data) async throws -> OwnerPhoto {
        let boundary = "BuddyBoundary.\(UUID().uuidString)"
        var body = Data()
        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"farmId\"\r\n\r\n")
        body.append(farmId)
        body.append("\r\n")
        body.appendMultipart(boundary: boundary, name: "photo", filename: "photo.jpg", mime: "image/jpeg", data: imageData)
        body.append("--\(boundary)--\r\n")
        let token = TravelerService.shared.token ?? anonKey
        guard let url = URL(string: baseURL + "/integrations/fincas/spots/\(spotId)/photos") else { throw APIError.invalidURL }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = body
        let (data, response) = try await APIClient.session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw APIError.unknown }
        dlog("🏪 [APIClient] POST owner photo spot=\(spotId.prefix(8)) → HTTP \(http.statusCode)")
        guard (200..<300).contains(http.statusCode) else {
            let msg = (try? JSONDecoder().decode(APIErrorResponse.self, from: data))?.error
            throw APIError.server(http.statusCode, msg ?? "No pudimos subir la foto")
        }
        struct R: Decodable { let photo: OwnerPhoto }
        return try JSONDecoder.buddy.decode(R.self, from: data).photo
    }

    func deleteOwnerPhoto(spotId: String, farmId: String, photoId: String) async throws {
        struct Ok: Decodable { let deleted: Bool? }
        let _: Ok = try await request(path: "/integrations/fincas/spots/\(spotId)/photos/\(photoId)?farmId=\(farmId)", method: "DELETE")
    }

    func setOwnerCover(spotId: String, farmId: String, photoId: String) async throws {
        struct Ok: Decodable { let cover: String? }
        let _: Ok = try await request(path: "/integrations/fincas/spots/\(spotId)/photos/\(photoId)/cover", method: "POST", body: ["farmId": farmId])
    }

    /// Productos de un lugar vinculado a un negocio de Apartalo (solo lectura).
    /// linked=false: el lugar aún no tiene dueño en Apartalo.
    func fetchSpotProducts(spotId: String, offset: Int = 0) async throws -> SpotProductsPage {
        try await request(path: "/integrations/fincas/spots/\(spotId)/products?offset=\(offset)&limit=20")
    }
}


struct SpotProductsPage: Decodable {
    let items: [FincasProduct]
    let total: Int?
    let hasMore: Bool?
    let linked: Bool?
}


// MARK: – Chat viajero ↔ negocio
struct BizConversationRef: Decodable, Hashable { let id: String; let businessName: String? }
struct BizCard: Codable, Hashable {
    var kind: String          // "place" | "product"
    var title: String
    var subtitle: String? = nil
    var price: String? = nil
    var imageUrl: String? = nil
    var productId: String? = nil
    var spotId: String? = nil
    var asDictionary: [String: Any] {
        var d: [String: Any] = ["kind": kind, "title": title]
        if let subtitle { d["subtitle"] = subtitle }
        if let price { d["price"] = price }
        if let imageUrl { d["imageUrl"] = imageUrl }
        if let productId { d["productId"] = productId }
        if let spotId { d["spotId"] = spotId }
        return d
    }
}
struct BizMessage: Decodable, Identifiable, Hashable {
    let id: String
    let senderRole: String
    let body: String
    let card: BizCard?
    let createdAt: String?
}
struct BizThread: Decodable {
    let side: String
    let messages: [BizMessage]
    /// Para abrir el perfil del visitante desde el chat del negocio.
    struct Conv: Decodable { let travelerId: String? }
    var conversation: Conv? = nil
    /// Reportar y bloquear (App Store 1.2): nil en servidores viejos.
    var blocked: Bool? = nil
    var blockedByMe: Bool? = nil
    /// Hasta cuándo leyó el otro lado (048): doble check en mis mensajes.
    var otherReadAt: String? = nil
}
struct BizConversation: Decodable, Identifiable, Hashable {
    let id: String
    let farmId: String?
    let spotId: String?
    let businessName: String?
    let travelerName: String?
    let lastMessage: String?
    let lastSender: String?
    let lastAt: String?
    /// Rediseño de Conexiones (1 Dic 2026, migración 048). nil en servidores viejos.
    var unread: Int? = nil
    var about: String? = nil
    var otherReadAt: String? = nil
    var photoUrl: String? = nil
    var category: String? = nil
}

struct ProductSearchHit: Decodable, Hashable {
    struct P: Decodable, Hashable { let id: String; let name: String; let price: Double? }
    let spotId: String
    let products: [P]
}

/// Foto que el dueño subió a su lugar. La de menor posición es la portada.
struct OwnerPhoto: Decodable, Identifiable, Hashable {
    let id: String
    let url: String
    let position: Int
}

/// Destino (distrito) donde un negocio entrega.
struct CoverageDestination: Decodable, Identifiable, Hashable {
    let id: String
    let name: String?
}
