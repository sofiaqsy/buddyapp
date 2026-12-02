import Foundation
import CoreLocation

// MARK: – APIClient · Matching y mensajes
extension APIClient {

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
