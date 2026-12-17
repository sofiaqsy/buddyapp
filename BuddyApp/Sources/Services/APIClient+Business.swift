import Foundation
import CoreLocation

// MARK: – Vínculo con fincas (buddy-core /v1/integrations/fincas, ADR-001)
struct FincasLinkAnswer: Decodable {
    struct Link: Decodable { let farmId: String; let businessId: String?; let name: String; let role: String }
    let status: String
    let links: [Link]?
}
extension APIClient {
    /// `restoreFarmIds`: negocios quitados con «Quitar negocio» que la persona vuelve a agregar a
    /// propósito. Sin ellos, buddy-core no vuelve a vincular un negocio quitado (Keyla, 4 Dic 2026).
    func linkFincasBusinesses(firebaseToken: String, restoreFarmIds: [String] = []) async throws -> FincasLinkAnswer {
        try await request(path: "/integrations/fincas/link", method: "POST",
                          body: Self.fincasLinkBody(firebaseToken: firebaseToken, restoreFarmIds: restoreFarmIds))
    }

    /// Cuerpo de POST /integrations/fincas/link: la sincronización no manda restoreFarmIds.
    static func fincasLinkBody(firebaseToken: String, restoreFarmIds: [String]) -> [String: Any] {
        var body: [String: Any] = ["firebaseToken": firebaseToken]
        if !restoreFarmIds.isEmpty { body["restoreFarmIds"] = restoreFarmIds }
        return body
    }

    /// Quita el vínculo de esta cuenta con el negocio.
    func unlinkFincasBusiness(farmId: String) async throws {
        struct R: Decodable { let unlinked: Bool }
        let _: R = try await request(path: "/integrations/fincas/links/\(farmId)", method: "DELETE")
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
    /// `asBusiness`: con qué cuenta se abre el chat. Quien le escribió a un negocio que también
    /// administra es las dos cosas, y el servidor lo tomaba siempre por el viajero (Keyla, 17 Dic 2026).
    func businessChatMessages(conversationId: String, asBusiness: Bool = false) async throws -> BizThread {
        try await request(path: "/integrations/business-chat/\(conversationId)/messages\(asBusiness ? "?as=business" : "")")
    }
    func sendBusinessChat(conversationId: String, body: String, card: BizCard?, asBusiness: Bool = false,
                          booking: BookingDraft? = nil) async throws -> BizMessage {
        var payload: [String: Any] = ["body": body]
        if let card { payload["card"] = card.asDictionary }
        if asBusiness { payload["as"] = "business" }
        if let booking { payload["booking"] = booking.asDictionary }
        return try await request(path: "/integrations/business-chat/\(conversationId)/messages", method: "POST", body: payload)
    }
    // MARK: Reservas (parte 1, 17 Dic 2026)
    func businessBookings(farmId: String) async throws -> [BizBooking] {
        struct R: Decodable { let bookings: [BizBooking] }
        let r: R = try await request(path: "/integrations/bookings?farmId=\(farmId)")
        return r.bookings
    }
    /// El negocio acepta la solicitud; el viajero, el horario propuesto que tiene en pantalla.
    func acceptBooking(_ b: BizBooking, asBusiness: Bool) async throws -> BizBooking {
        var body: [String: Any] = [:]
        if asBusiness { body["as"] = "business" } else {
            if let d = b.proposedDate { body["date"] = d }
            if let t = b.proposedTime { body["time"] = t }
        }
        return try await request(path: "/integrations/bookings/\(b.id)/accept", method: "POST", body: body)
    }
    func proposeBooking(_ b: BizBooking, date: String, time: String, returnTime: String?) async throws -> BizBooking {
        var body: [String: Any] = ["date": date, "time": time]
        if let returnTime { body["returnTime"] = returnTime }
        return try await request(path: "/integrations/bookings/\(b.id)/propose", method: "POST", body: body)
    }
    func cancelBooking(_ b: BizBooking) async throws -> BizBooking {
        try await request(path: "/integrations/bookings/\(b.id)/cancel", method: "POST", body: [:])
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
    func reportBusinessChat(conversationId: String, reason: String, asBusiness: Bool = false) async throws {
        struct R: Decodable { let ok: Bool }
        let _: R = try await request(path: "/integrations/business-chat/\(conversationId)/report", method: "POST",
                                     body: asBusiness ? ["reason": reason, "as": "business"] : ["reason": reason])
    }
    func blockBusinessChat(conversationId: String, asBusiness: Bool = false) async throws {
        struct R: Decodable { let ok: Bool }
        let _: R = try await request(path: "/integrations/business-chat/\(conversationId)/block", method: "POST", body: asBusiness ? ["as": "business"] : [:])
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
        await refreshInicioAfterOwnerChange("ubicación agregada")
    }

    func releaseFincasSpot(spotId: String, farmId: String) async throws {
        struct Ok: Decodable { let released: Bool? }
        let _: Ok = try await request(path: "/integrations/fincas/spots/\(spotId)/claim/\(farmId)", method: "DELETE")
        await refreshInicioAfterOwnerChange("ubicación quitada")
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
        var reference: String? = nil
        var reachModes: [String]? = nil
        var entry: EntryInfo? = nil
        /// Negocio · Lugar turístico (migración 056): nil = desactivado.
        var touristKind: String? = nil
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
        struct Step: Decodable, Equatable {
            let title: String
            var detail: String? = nil
            /// Ubicación → Cómo llegar (Keyla, 3 Dic 2026): a_pie | mototaxi | auto | bus, minutos y costo aproximado.
            var mode: String? = nil
            var minutes: Int? = nil
            var cost: Double? = nil
            static let modes = [("a_pie", "A pie"), ("mototaxi", "Mototaxi"), ("auto", "Auto"), ("bus", "Bus")]
            static func modeLabel(_ m: String) -> String { modes.first { $0.0 == m }?.1 ?? m.capitalized }
            /// Línea gris bajo el paso: «Mototaxi · 10 min · S/ 5 aprox.»; los pasos viejos muestran su detalle.
            var summary: String? {
                var parts: [String] = []
                if let mode { parts.append(Self.modeLabel(mode)) }
                if let minutes { parts.append("\(minutes) min") }
                if let cost { parts.append("S/ \(cost == cost.rounded() ? String(Int(cost)) : String(format: "%.2f", cost)) aprox.") }
                return parts.isEmpty ? detail : parts.joined(separator: " · ")
            }
        }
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
        /// Punto de partida de «Cómo llegar» (migración 057).
        var startPoint: String? = nil
        static let empty = VisitInfo(entryFee: nil, walkMinutes: nil, difficulty: nil, bestTime: nil, steps: [], bring: [],
                                     safetyNote: nil, hasSignal: nil, reviewedAt: nil)
        /// Entrada gratis: el texto dice «Gratis» o «Libre».
        var isFree: Bool {
            guard let f = entryFee?.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) else { return false }
            return f.contains("gratis") || f.contains("libre")
        }
        var hasFacts: Bool { entryFee != nil || walkMinutes != nil || difficulty != nil || bestTime != nil }
        static func label(difficulty d: String) -> String {
            switch d { case "facil": return "Fácil"; case "moderada": return "Media"; case "dificil": return "Difícil"; default: return d.capitalized }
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
        await refreshInicioAfterOwnerChange("horario")
    }

    /// Mover el punto y la referencia de una ubicación (Keyla, 2 Dic 2026).
    func saveSpotPlace(spotId: String, farmId: String, lat: Double? = nil, lng: Double? = nil, reference: String? = nil,
                       reachModes: [String]? = nil) async throws {
        struct Ok: Decodable {}
        var body: [String: Any] = ["farmId": farmId]
        if let lat, let lng { body["lat"] = lat; body["lng"] = lng }
        if let reference { body["reference"] = reference }
        if let reachModes { body["reachModes"] = reachModes }
        let _: Ok = try await request(path: "/integrations/fincas/spots/\(spotId)/place", method: "PUT", body: body)
        await refreshInicioAfterOwnerChange("ubicación editada")
    }

    /// Negocio · Entrada (Keyla, 3 Dic 2026): precio al llegar, sin reserva.
    func saveSpotEntry(spotId: String, farmId: String, entry: EntryInfo) async throws {
        struct Ok: Decodable { let entry: EntryInfo }
        let body: [String: Any] = ["farmId": farmId, "charges": entry.charges,
                                   "rates": entry.rates.map { ["name": $0.name, "note": ($0.note as Any?) ?? NSNull(), "price": $0.price] as [String: Any] },
                                   "includes": entry.includes]
        let _: Ok = try await request(path: "/integrations/fincas/spots/\(spotId)/entry", method: "PUT", body: body)
    }

    /// Negocio · Lugar turístico (Keyla, 3 Dic 2026). Entrada y descripción no van aquí.
    struct TouristDraft: Equatable {
        var enabled = false
        var kind: String? = nil
        var walkMinutes: Int? = nil
        var difficulty: String? = nil
        var bestTime: String? = nil
        var hasSignal: Bool? = nil
        var bring: [String] = []
        var safetyNote: String? = nil
    }

    /// Negocio · Ubicación → Cómo llegar (Keyla, 3 Dic 2026). Sin pasos se guarda vacío.
    func saveHowToGet(spotId: String, farmId: String, startPoint: String?, steps: [VisitInfo.Step]) async throws {
        struct Ok: Decodable {}
        let body: [String: Any] = [
            "farmId": farmId,
            "start_point": (steps.isEmpty ? nil : startPoint) ?? NSNull(),
            "steps": steps.map { ["title": $0.title, "mode": ($0.mode as Any?) ?? NSNull(),
                                  "minutes": ($0.minutes as Any?) ?? NSNull(), "cost": ($0.cost as Any?) ?? NSNull()] as [String: Any] },
        ]
        let _: Ok = try await request(path: "/integrations/fincas/spots/\(spotId)/how-to-get", method: "PUT", body: body)
        await VisitInfoStore.shared.forget(spotId)
    }

    func saveSpotTourist(spotId: String, farmId: String, draft d: TouristDraft) async throws {
        struct Ok: Decodable {}
        var body: [String: Any] = ["farmId": farmId, "enabled": d.enabled]
        if d.enabled {
            body["kind"] = d.kind ?? ""
            body["walk_minutes"] = d.walkMinutes ?? NSNull()
            body["difficulty"] = d.difficulty ?? NSNull()
            body["best_time"] = d.bestTime ?? NSNull()
            body["has_signal"] = d.hasSignal ?? NSNull()
            body["bring"] = d.bring
            body["safety_note"] = d.safetyNote ?? NSNull()
        }
        let _: Ok = try await request(path: "/integrations/fincas/spots/\(spotId)/tourist", method: "PUT", body: body)
        await refreshInicioAfterOwnerChange("lugar turístico editado")
    }

    /// Negocios con «Lugar turístico» activado: id (minúsculas) → tipo. Vacío si falla.
    func fetchTouristBusinesses() async -> [String: String] {
        struct Item: Decodable { let id: String; let kind: String }
        struct R: Decodable { let items: [Item] }
        guard let r: R = try? await request(path: "/places/tourist-businesses") else { return [:] }
        return Dictionary(r.items.map { ($0.id.lowercased(), $0.kind) }, uniquingKeysWith: { a, _ in a })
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
        await refreshInicioAfterOwnerChange("ubicación sin local")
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
    /// Solo en la respuesta al pedir una reserva.
    var booking: BizBooking? = nil
}
/// Una reserva de un servicio. Fecha y hora son las del negocio (Perú).
struct BizBooking: Decodable, Identifiable, Hashable {
    let id: String
    let conversationId: String
    var messageId: String? = nil
    var productId: String? = nil
    let serviceName: String
    let date: String          // 2026-12-19
    let time: String          // 09:00
    var returnTime: String? = nil
    var routeFrom: String? = nil
    var routeTo: String? = nil
    let people: Int
    let total: Double
    var note: String? = nil
    /// pending | proposed | confirmed | cancelled | expired
    var status: String
    var proposedDate: String? = nil
    var proposedTime: String? = nil
    var proposedReturnTime: String? = nil
    let createdAt: String
    /// Solo el primer nombre, y solo para el negocio.
    var travelerName: String? = nil
}
/// Lo que se manda al pedir. La llave hace que reintentar no pida dos veces.
struct BookingDraft: Hashable {
    var clientKey = UUID().uuidString.lowercased()
    var productId: String
    var serviceName: String
    var unit: String?
    var date: String
    var time: String
    var returnTime: String?
    var routeFrom: String?
    var routeTo: String?
    var people: Int
    var total: Double
    var note: String?
    var asDictionary: [String: Any] {
        var d: [String: Any] = ["clientKey": clientKey, "productId": productId, "serviceName": serviceName,
                                "date": date, "time": time, "people": people, "total": total]
        d["unit"] = unit; d["returnTime"] = returnTime; d["routeFrom"] = routeFrom; d["routeTo"] = routeTo; d["note"] = note
        return d
    }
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
    /// Estado de cada reserva del chat; nil si no se pudo leer.
    var bookings: [BizBooking]? = nil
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


/// Entrada de un negocio (spot.entry): tarifas que se pagan al llegar.
struct EntryInfo: Codable, Equatable {
    var charges: Bool
    var rates: [Rate]
    var includes: [String]
    struct Rate: Codable, Equatable, Identifiable {
        var id = UUID()
        var name: String
        var note: String?
        var price: Double
        enum CodingKeys: String, CodingKey { case name, note, price }
    }
    /// «Desde S/ 5» = la tarifa más baja mayor que cero (si todas son 0, «Gratis»).
    var fromPrice: Double? { rates.map(\.price).filter { $0 > 0 }.min() }
    static func money(_ v: Double) -> String { v == 0 ? "Gratis" : String(format: "S/ %.2f", v) }
}
