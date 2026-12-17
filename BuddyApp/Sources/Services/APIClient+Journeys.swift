import Foundation
import CoreLocation

// MARK: – APIClient · Journeys, me gusta y trips
extension APIClient {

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
            Telemetry.used(.publishPost)
        } catch {
            Telemetry.used(.publishPost, ok: false)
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
            Telemetry.used(.publishPost)
        } catch {
            Telemetry.used(.publishPost, ok: false)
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
}
