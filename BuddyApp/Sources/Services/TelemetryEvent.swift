import Foundation

// MARK: – Eventos de Buddy (catálogo v1, 27 Nov 2026; uso de pantallas y funciones, 17 Dic 2026)
//
// Solo existen los eventos de esta lista, con estos datos. Nunca nombres,
// correos, teléfonos, mensajes, texto buscado ni ubicaciones: al ser un enum,
// no hay forma de mandar otra cosa. El contrato vive en buddy-core
// (src/lib/telemetry/event-schema.json), que rechaza lo que no cumpla.
enum TelemetryEvent: Equatable, Sendable {
    enum APIError: String, Sendable { case timeout, offline, http, decode, other }
    enum PhotoContext: String, Sendable { case place, product, trip, profile }
    enum PhotoReason: String, Sendable { case network, decode, not_found }
    enum Source: String, Sendable { case inicio, search, map, community, chat, other }
    enum Card: String, Sendable { case place, product, none }
    enum Screen: String, Sendable, CaseIterable {
        case inicio, community, conexiones, yo, search, place, map, list, transport, product, reserve, chat
        case publication, city, settings, share
        case travelerProfile = "traveler_profile", statusView = "status_view", statusCreate = "status_create"
        case recommend, createPost = "create_post", publishPost = "publish_post", photoCapture = "photo_capture"
        case signIn = "sign_in"
        case businessHome = "business_home", newProduct = "new_product", addBusiness = "add_business"
    }
    enum Exit: String, Sendable { case forward, back, tab, background }
    /// Lo que la persona logra hacer. Se cuenta cuando el servidor lo confirma.
    enum Feature: String, Sendable, CaseIterable {
        case savePlace = "save_place", saveProduct = "save_product", savePost = "save_post"
        case likePost = "like_post", likeStatus = "like_status", commentPost = "comment_post", follow
        case share, chatBusiness = "chat_business", chatPerson = "chat_person", askLocal = "ask_local"
        case proposePlace = "propose_place", publishPost = "publish_post", publishStatus = "publish_status"
        case editProfile = "edit_profile"
        case addBusiness = "add_business", createProduct = "create_product", editBusiness = "edit_business"
    }

    // Técnicos (essential)
    case appStarted(cold: Bool, ms: Int)
    case apiFailed(route: String, status: Int?, ms: Int, error: APIError, trace: String?)
    case screenLoaded(Screen, ms: Int, fromCache: Bool)
    case photoFailed(PhotoContext, PhotoReason)
    case offlineChanged(offline: Bool, offlineMs: Int?)
    // Uso (analytics): la persona los puede apagar en Yo
    case placeOpened(id: String, Source, searchId: UUID?)
    case searchDone(id: UUID, length: Int, results: Int, productHits: Int)
    case searchNoResults(id: UUID, length: Int)
    case directionsOpened(placeId: String)
    case businessQuestionSent(businessId: String, conversationId: String, Card)
    case screenViewed(Screen, ms: Int, taps: Int, Exit)
    case featureUsed(Feature, ok: Bool)
    case rapidTaps(Screen)

    enum Category: String, Codable, Sendable { case essential, analytics }

    var name: String {
        switch self {
        case .appStarted: return "app_started"
        case .apiFailed: return "api_failed"
        case .screenLoaded: return "screen_loaded"
        case .photoFailed: return "photo_failed"
        case .offlineChanged: return "offline_changed"
        case .placeOpened: return "place_opened"
        case .searchDone: return "search_done"
        case .searchNoResults: return "search_no_results"
        case .directionsOpened: return "directions_opened"
        case .businessQuestionSent: return "business_question_sent"
        case .screenViewed: return "screen_viewed"
        case .featureUsed: return "feature_used"
        case .rapidTaps: return "rapid_taps"
        }
    }

    var category: Category {
        switch self {
        case .appStarted, .apiFailed, .screenLoaded, .photoFailed, .offlineChanged: return .essential
        default: return .analytics
        }
    }

    var kind: String {
        switch self {
        case .appStarted, .screenLoaded: return "timing"
        case .apiFailed, .photoFailed: return "error"
        default: return "event"
        }
    }

    var screen: String? {
        switch self {
        case .screenLoaded(let s, _, _), .screenViewed(let s, _, _, _), .rapidTaps(let s): return s.rawValue
        case .placeOpened, .directionsOpened: return Screen.place.rawValue
        case .searchDone, .searchNoResults: return Screen.search.rawValue
        case .businessQuestionSent: return Screen.chat.rawValue
        default: return nil
        }
    }

    var trace: String? {
        if case .apiFailed(_, _, _, _, let t) = self { return t }
        return nil
    }

    var props: [String: TelemetryValue] {
        func ms(_ v: Int) -> TelemetryValue { .int(min(max(v, 0), 600_000)) }
        switch self {
        case .appStarted(let cold, let t): return ["cold": .bool(cold), "duration_ms": ms(t)]
        case .apiFailed(let route, let status, let t, let error, _):
            var p: [String: TelemetryValue] = ["route": .string(route), "duration_ms": ms(t), "error": .string(error.rawValue)]
            if let status { p["status_code"] = .int(min(max(status, 0), 599)) }
            return p
        case .screenLoaded(_, let t, let cache): return ["duration_ms": ms(t), "from_cache": .bool(cache)]
        case .photoFailed(let c, let r): return ["context": .string(c.rawValue), "reason": .string(r.rawValue)]
        case .offlineChanged(let off, let t):
            var p: [String: TelemetryValue] = ["offline": .bool(off)]
            if let t { p["offline_ms"] = .int(max(t, 0)) }
            return p
        case .placeOpened(let id, let source, let search):
            var p: [String: TelemetryValue] = ["place_id": .string(id), "source": .string(source.rawValue)]
            if let search { p["search_id"] = .string(search.uuidString.lowercased()) }
            return p
        case .searchDone(let id, let length, let results, let hits):
            return ["search_id": .string(id.uuidString.lowercased()), "query_length": .int(min(length, 200)),
                    "has_results": .bool(results > 0), "results": .int(results), "product_hits": .int(hits)]
        case .searchNoResults(let id, let length):
            return ["search_id": .string(id.uuidString.lowercased()), "query_length": .int(min(length, 200))]
        case .directionsOpened(let id): return ["place_id": .string(id)]
        case .screenViewed(_, let t, let taps, let exit):
            return ["duration_ms": ms(t), "taps": .int(min(taps, 1000)), "exit": .string(exit.rawValue)]
        case .featureUsed(let f, let ok): return ["feature": .string(f.rawValue), "ok": .bool(ok)]
        case .rapidTaps: return [:]
        case .businessQuestionSent(let b, let c, let card):
            return ["business_id": .string(b), "conversation_id": .string(c), "card": .string(card.rawValue)]
        }
    }

    /// Un id con otra forma (p. ej. "google:…") haría que el servidor rechace el evento: no se guarda.
    var hasValidIds: Bool {
        props.allSatisfy { key, value in
            guard key.hasSuffix("_id"), case .string(let s) = value else { return true }
            return s.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil
        }
    }

    /// "/places/3f2b…/context?lat=…" → "/v1/places/:id/context": la ruta sin ids ni datos.
    static func route(_ path: String) -> String {
        let clean = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let parts = clean.split(separator: "/").map { s -> String in
            s.count <= 32 && s.range(of: "^[a-z_-]+$", options: .regularExpression) != nil ? String(s) : ":id"
        }
        return String(("/v1/" + parts.joined(separator: "/")).prefix(120))
    }
}

extension TelemetryEvent.Feature {
    /// Qué función es una petición que guarda algo. nil = no se cuenta (leer, deshacer, trabajo interno).
    static func from(_ method: String, _ path: String) -> Self? {
        guard method == "POST" || method == "PUT" || method == "PATCH" else { return nil }
        let r = TelemetryEvent.route(path).dropFirst(3)   // sin "/v1"
        switch r {
        case "/integrations/fincas/spots/:id/save", "/favorites/:id/:id": return .savePlace
        case "/places/products/:id/save": return .saveProduct
        case "/trips/:id/save": return .savePost
        case "/trips/:id/like", "/journeys/:id/like": return .likePost
        case "/statuses/:id/like": return .likeStatus
        case "/trips/:id/comments": return .commentPost
        case "/travelers/:id/follow": return .follow
        case "/integrations/business-chat/:id/messages": return .chatBusiness
        case "/messages/:id": return method == "POST" ? .chatPerson : nil
        case "/matching/request": return .askLocal
        case "/places/propose": return .proposePlace
        case "/users/:id": return method == "PATCH" ? .editProfile : nil
        default:
            let edits = ["categories", "profile", "hours", "place", "entry", "how-to-get", "tourist", "coverage"]
            if method == "PUT", r.hasPrefix("/integrations/fincas/"), let last = r.split(separator: "/").last,
               edits.contains(String(last)) { return .editBusiness }
            return nil
        }
    }
}

enum TelemetryValue: Codable, Equatable, Sendable {
    case string(String), int(Int), bool(Bool)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int.self) { self = .int(i) }
        else { self = .string(try c.decode(String.self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .int(let i): try c.encode(i)
        case .bool(let b): try c.encode(b)
        }
    }
}

/// Un evento tal como viaja (event-schema.json v1).
struct TelemetryRecord: Codable, Equatable, Sendable {
    var v = 1
    let event_id: String
    let event: String
    let category: TelemetryEvent.Category
    let kind: String
    let ts: String
    let session_id: String
    let install_id: String
    let trace_id: String?
    var platform = "ios"
    let app_version: String
    let os_version: String
    let device_class: String
    let network: String
    let screen: String?
    let props: [String: TelemetryValue]
}
