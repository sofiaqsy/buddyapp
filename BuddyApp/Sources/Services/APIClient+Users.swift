import Foundation
import CoreLocation

// MARK: – APIClient · Avatar, storage y usuarios
extension APIClient {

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

    /// Nombre del perfil (Editar perfil, IdentitySheet). Antes iba a /auth/profile,
    /// que buddy-core ya no tiene (404 desde el 4 Dic 2026).
    func updateUserName(travelerId: String, fullName: String) async throws {
        try await requestVoid(path: "/users/\(travelerId)", method: "PATCH", body: ["full_name": fullName])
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
}
