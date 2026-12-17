import Foundation

// MARK: – API Response Models
// These map 1:1 to buddy-core JSON responses (snake_case → camelCase via decoder)

// MARK: Location Resolution — POST /location/resolve
struct APILocationResolution: Decodable {
    let destinationId: String
    let destinationName: String
    let distanceMeters: Int
    let matchedBy: String  // "polygon" | "radius"
    let confidence: Double
}

// MARK: Buddy Coverage — sent to PATCH /buddy/me to declare where the buddy can help.
// The backend (DestinationService) is responsible for resolving coordinates and
// creating the destination if it doesn't exist yet. The client never manages
// destination_ids or active_zone_ids directly.

struct BuddyCoverageInput: Codable {
    let destinationId: String?   // non-nil when user picked an existing catalog destination
    let city: String
    let countryCode: String
    let latitude: Double?        // provided for new cities not yet in the catalog
    let longitude: Double?

    init(destinationId: String? = nil, city: String, countryCode: String,
         latitude: Double? = nil, longitude: Double? = nil) {
        self.destinationId = destinationId
        self.city          = city
        self.countryCode   = countryCode
        self.latitude      = latitude
        self.longitude     = longitude
    }

    init(from destination: APIDestination) {
        self.init(destinationId: destination.id,
                  city: destination.city,
                  countryCode: destination.country,
                  latitude: destination.lat,
                  longitude: destination.lng)
    }
}

// MARK: Place Search — resultado unificado de GET /search/places
// El cliente solo conoce "lugares". Un lugar puede tener más o menos capacidades.

struct APIPlaceResult: Decodable, Identifiable {
    let id: String
    let source: String   // "place" | "destination" | "nominatim"
    let title: String
    let subtitle: String?
    let lat: Double?
    let lng: Double?
}

// MARK: Resolved Place — POST /places/resolve (lugar geográfico, tabla `place`)

struct APIResolvedPlace: Decodable {
    let id: String
    let name: String
    let city: String?
    let country: String?
    let destinationId: String?

    enum CodingKeys: String, CodingKey {
        case id, name, city, country
        case destinationId = "destination_id"
    }
}

// MARK: Place Context — GET /places/:id/context

struct APIPlaceGuideSpot: Decodable, Identifiable {
    let id: String
    let name: String
    let lat: Double
    let lng: Double
    let coverUrl: String?
    /// "pending" mientras espera aprobación — solo llega a quien lo propuso.
    /// var con default: los init manuales existentes (BuddyProfileView) no lo pasan.
    var status: String? = nil
    /// Categoría curada del lugar (nombre + icono SF Symbol). /places/in-bounds
    /// la manda; los init manuales existentes no la pasan.
    var placeCategory: APIPlaceCategory? = nil
    /// Ficha de Google Maps del spot, o nil si no está vinculado. Solo la manda
    /// /places/in-bounds; los init manuales existentes no la pasan.
    var googleMapsUrl: String? = nil

    var isPendingApproval: Bool { status == "pending" }

    var asPlace: Place {
        Place(
            id: UUID(uuidString: id) ?? UUID(),
            name: name,
            description: "",
            stickerSymbol: placeCategory?.icon ?? "mappin.circle.fill",
            stickerEmoji: "📍",
            category: .culture,
            categoryIcon: placeCategory?.icon,
            categoryName: placeCategory?.name,
            latitude: lat,
            longitude: lng,
            radiusMeters: 50,
            coverUrl: coverUrl,
            googleMapsUrl: googleMapsUrl
        )
    }
}

/// GET /places/in-bounds — lugares dentro del rectángulo visible del mapa.
struct APISpotsInBoundsResponse: Decodable {
    let spots: [APIPlaceGuideSpot]
    /// true si había más lugares que el límite (se devolvieron los más céntricos).
    let truncated: Bool?
    /// true si el mapa está tan alejado que no se piden lugares.
    let tooWide: Bool?
}

struct APIPlaceGuide: Decodable {
    let spotCount: Int
    let visitCount: Int
    let stickerCount: Int
    let lat: Double?
    let lng: Double?
    let spots: [APIPlaceGuideSpot]?     // preview: hasta 50 spots para el mapa
    let hasMoreSpots: Bool?             // true si hay más de 50 spots en la guía
    let destId: String?                 // UUID del destination vinculado (para crear nuevos spots)
}

struct APIPlaceGuideSpotsPage: Decodable {
    let spots: [APIPlaceGuideSpot]
    let nextCursor: String?
    let hasMore: Bool
}

struct APIPlaceContext: Decodable {
    let buddies: Int
    let totalBuddies: Int
    let stories: Int
    let status: String   // "active" | "growing" | "busy" | "pioneer"
}

// MARK: Destination

struct APIDestination: Decodable, Identifiable {
    let id: String
    let name: String
    let city: String
    let country: String
    let lat: Double
    let lng: Double
    let radiusMeters: Int?
    let coverUrl: String?
    /// Frase corta del destino para el Inicio (migración 025). nil = sin frase.
    var slogan: String? = nil
    /// "destination" | "place": la búsqueda de destinos mezcla lugares
    /// geográficos (tabla place). La cobertura solo acepta destinos.
    var source: String? = nil
    let active: Bool
    let places: [APIPlace]?
    let howToGetThere: String?
    let lodgingTips: String?
    let transportInfo: TransportInfo?
}

struct TransportInfo: Decodable {
    let bus: BusOption?
    let car: CarOption?
    let buddyHelp: Bool?

    struct BusOption: Decodable {
        let enabled: Bool
        let ticketUrl: String?
        let duration: String?
        let companies: [String]?
        let notes: String?
        enum CodingKeys: String, CodingKey {
            case enabled, duration, companies, notes
            case ticketUrl = "ticket_url"
        }
    }

    struct CarOption: Decodable {
        let enabled: Bool
        let routes: [CarRoute]?
        struct CarRoute: Decodable {
            let name: String
            let description: String
        }
    }

    enum CodingKeys: String, CodingKey {
        case bus, car
        case buddyHelp = "buddy_help"
    }
}

// MARK: Place

struct APIPlace: Decodable, Identifiable {
    let id: String
    let destinationId: String?
    let name: String
    let description: String?
    let placeType: String?
    let lat: Double
    let lng: Double
    let geofenceRadius: Int?
    let active: Bool?
    let coverUrl: String?
    let featured: Bool?
    let placeCategory: APIPlaceCategory?
    let stickerCatalog: [APIStickerCatalog]?

    // Convenience: map to existing Place model
    var asPlace: Place {
        Place(
            id: UUID(uuidString: id) ?? UUID(),
            name: name,
            description: description ?? "",
            stickerSymbol: placeCategory?.icon ?? "mappin.circle.fill",
            stickerEmoji: stickerCatalog?.first?.emoji ?? "",
            stickerImageUrl: stickerCatalog?.first?.imageUrl,
            stickerId: stickerCatalog?.first?.id,
            category: placeTypeToCategory(placeType ?? ""),
            categoryIcon: placeCategory?.icon,
            categoryName: placeCategory?.name,
            latitude: lat,
            longitude: lng,
            radiusMeters: Double(geofenceRadius ?? 50),
            coverUrl: coverUrl,
            featured: featured ?? false
        )
    }
}

private func placeTypeToCategory(_ type: String) -> Place.Category {
    switch type {
    case "cafe":       return .cafe
    case "park":       return .nature
    case "landmark":   return .culture
    case "market":     return .market
    case "activity":   return .nature
    default:           return .culture
    }
}

struct APIPlaceCategory: Decodable {
    let name: String
    let icon: String?
}

// MARK: Sticker

struct APIStickerCatalog: Decodable, Identifiable {
    let id: String
    let name: String
    let emoji: String?
    let rarity: String
    let description: String?
    let imageUrl: String?
}

struct APIUserSticker: Decodable, Identifiable {
    let id: String
    let userId: String
    let stickerId: String
    let unlockedAt: Date
    let stickerCatalog: APIStickerCatalog?
}

// MARK: Journey

struct APIJourney: Decodable, Identifiable, Hashable {
    static func == (lhs: APIJourney, rhs: APIJourney) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    let id: String
    let userId: String?
    let title: String?
    /// Descripción opcional al publicar (Keyla, 28 Nov 2026).
    let description: String?
    /// Sitios destacados del trip, en el orden elegido (feed: spot_names).
    var spotNames: [String]? = nil
    let coverUrl: String?
    var status: String
    let isPublic: Bool?
    let likesCount: Int?
    let createdAt: Date?
    let arrivalAt: Date?
    let departureAt: Date?
    let destination: APIDestinationRef?
    let place: APIPlaceRef?               // para journeys GPS-only (sin destination)
    let spot: APISpotRef?                 // el local exacto que el buddy documentó
    let users: APIUserRef?
    let journeyPlace: [APIJourneyPlace]?
    let buddyCount: Int?
    let destinationId: String?
    let placeId: String?         // para journeys GPS-only (sin destination)
    let spotId: String?          // spot curado elegido en "Compartir un lugar"
    let tripId: String?          // contenedor: varios lugares = un viaje
    let knowsHowToGet: Bool?
    let hasLodging: Bool?
    // Agregados del feed "Historias de viajeros"
    let momentCount: Int?
    let placeCount: Int?
    let stickerCount: Int?
    let pageThumbs: [String]?   // portadas compuestas (para el collage del álbum)
    /// Me gusta y Guardar de Comunidad (Keyla, 29 Nov 2026): vienen del feed.
    var likedByMe: Bool? = nil
    var savedByMe: Bool? = nil
    /// Comentarios visibles (Keyla, 1 Dic 2026): vienen del feed.
    var commentsCount: Int? = nil

    var daysUntilArrival: Int? {
        guard let date = arrivalAt else { return nil }
        return Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()), to: Calendar.current.startOfDay(for: date)).day
    }

    /// Duración del viaje en días (llegada → salida), si ambas existen
    var durationDays: Int? {
        guard let a = arrivalAt, let d = departureAt, d >= a else { return nil }
        let days = Calendar.current.dateComponents([.day],
            from: Calendar.current.startOfDay(for: a),
            to: Calendar.current.startOfDay(for: d)).day ?? 0
        return max(1, days)
    }

    func withStatus(_ newStatus: String) -> APIJourney {
        var copy = self; copy.status = newStatus; return copy
    }
}

struct APIDestinationRef: Decodable {
    let id: String?
    let name: String
    let city: String
    let coverUrl: String?
    var lat: Double? = nil
    var lng: Double? = nil
}

struct APIPlaceRef: Decodable {
    let id: String
    let name: String
    let city: String?
    let geoClass: String?   // "amenity", "shop", "tourism"... vs "place"/"boundary" (ciudad, no POI)
    let geoType: String?    // "cafe", "hotel"... vs "city"/"town"/"village"/"administrative"

    /// false cuando el geocoding solo resolvió al nivel de ciudad/distrito
    /// administrativo — no es un lugar específico (cafetería, hospedaje, etc.)
    /// que un buddy pueda "compartir". Ver findOrCreatePlace en buddy-core/src/lib/geo.js.
    var isSpecificPlace: Bool {
        if let geoClass {
            if geoClass == "boundary" { return false }
            if geoClass == "place", let geoType,
               ["city", "town", "village", "administrative", "suburb", "neighbourhood"].contains(geoType) {
                return false
            }
            return true
        }
        // Sin geo_class: o el backend aún no expone esos campos, o es una fila
        // antigua. Heurística equivalente — un place a nivel ciudad tiene el
        // mismo name que su city ("Lima"/"Lima"); un POI real no ("Cafetería
        // Rosal" en city "Lima").
        guard let city, !city.isEmpty else { return false }
        return name.caseInsensitiveCompare(city) != .orderedSame
    }
}

/// Spot curado del catálogo (tabla `spot`) — el local concreto: "Aneczú",
/// no la ciudad "Villa Rica".
struct APISpotRef: Decodable {
    let id: String
    let name: String
    let lat: Double?
    let lng: Double?
    let coverUrl: String?
    /// "approved" | "pending" — pending = propuesto por un buddy, aún sin
    /// aprobar en el admin. El buddy ya puede documentarlo mientras tanto.
    let status: String?

    var isPendingApproval: Bool { status == "pending" }
}

/// Categoría del catálogo de lugares (tabla `spot_category`). `icon` ya viene
/// como nombre de SF Symbol desde el backend, así que se pinta directo.
struct APISpotCategory: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let icon: String?
}

struct APISpotCategoriesResponse: Decodable {
    let categories: [APISpotCategory]
}

/// Resultado de GET /places/nearby — spot curado con su distancia al GPS.
struct APINearbySpot: Decodable, Identifiable {
    let id: String
    let name: String
    let lat: Double?
    let lng: Double?
    let coverUrl: String?
    let destinationId: String?
    /// nil solo en /places/search sin coordenadas — /places/nearby siempre lo trae.
    let distanceMeters: Int?
    let destination: APIDestinationRef?
    /// "approved" | "pending". Las pendientes aparecen a propósito: son
    /// lugares que otro buddy ya propuso, y elegirlas evita duplicarlos.
    let status: String?

    var isPendingApproval: Bool { status == "pending" }
    /// Solo /places/nearby lo manda. Sirve para no ofrecer plazas ni miradores
    /// al dar de alta un negocio (Keyla, 4 Dic 2026).
    struct CategoryRef: Decodable { let name: String? }
    var category: CategoryRef? = nil
    var isPublicPlace: Bool { HomeRowsView.touristCategories.contains(category?.name ?? "") }

    /// "a 40 m" / "a 1,2 km" — la pista que necesita el buddy para saber cuál
    /// de los locales cercanos es en el que está parado. Sin distancia cae al
    /// nombre del destino, que al menos ubica el resultado.
    var distanceLabel: String {
        guard let d = distanceMeters else { return destination?.name ?? "" }
        return d < 1000 ? "a \(d) m" : String(format: "a %.1f km", Double(d) / 1000)
    }
}

struct APINearbySpotsResponse: Decodable {
    let spots: [APINearbySpot]
    /// Solo lo manda /places/nearby; /places/search devuelve únicamente `spots`.
    let radius: Int?
}

/// Buddy mostrado en la tarjeta de un lugar. Es un buddy del DESTINO (así se
/// asignan), no del local — por eso la tarjeta lo rotula "N buddies en Lima".
struct APIPlaceBuddy: Codable, Hashable {
    let fullName: String?
    let avatarUrl: String?
    /// Solo lo trae GET /destinations/:id/buddies (la pestaña "Buddies" del
    /// detalle de lugar). El array embebido en place_cards_nearby no lo manda.
    let isAvailable: Bool?

    var initial: String {
        String(fullName?.trimmingCharacters(in: .whitespaces).first ?? "B").uppercased()
    }
}

struct APIDestinationBuddiesResponse: Decodable {
    let buddies: [APIPlaceBuddy]
}

/// Tarjeta del carrusel "Lugares por aquí": el sujeto es el LUGAR, no la foto
/// ni quien la subió. Ver place_cards_nearby en buddy-core.
/// Hashable (por id) para poder empujarla a un NavigationPath — abrir su mapa
/// tiene que ser un push dentro del NavigationStack existente, no un modal:
/// un .fullScreenCover SIEMPRE tapa la barra de tabs de la app, un push no.
/// Una foto del lugar CON SU AUTOR. Un sitio puede estar documentado por
/// varias personas y el carrusel dibuja una card por foto: con un solo autor
/// por lugar, todas quedaban firmadas por quien publicó la última.
struct APIPlaceCoverPhoto: Codable, Hashable {
    let url: String
    let authorName: String?
    let authorAvatarUrl: String?
}

/// Autor de una foto de Google (el crédito es obligatorio al mostrarla).
struct APIGooglePhotoAuthor: Decodable, Hashable {
    let name: String
    let uri: String?
}

/// Una foto de Google de un lugar. `imagePath` es una ruta de BuddyApp (no de
/// Google) con un token de pocos minutos: la imagen la baja el servidor.
struct APIGooglePhoto: Decodable, Hashable, Identifiable {
    var id: String { imagePath }
    let imagePath: String
    let width: Int?
    let height: Int?
    let authors: [APIGooglePhotoAuthor]
}

/// GET /places/google/spot-photos/{spotId}. Nada de esto se guarda en el
/// dispositivo: ni el modelo ni las imágenes (solo memoria, mientras se ve).
struct APIGooglePlacePhotos: Decodable {
    let photos: [APIGooglePhoto]
    let attribution: String?
    /// Ficha del lugar en Google Maps (Stage 1): la "foto de origen".
    let googleMapsUrl: String?
}

/// Un lugar descubierto con Google (GET /feed/discover). NO es un Spot de BuddyApp:
/// no tiene destino ni guía. Vive solo en memoria mientras el Inicio está abierto;
/// nada de esto se guarda en el dispositivo (ni en SpotsStore ni en ImageCache).
struct APIDiscoverItem: Decodable, Identifiable, Hashable {
    let id: String            // "google:<placeId>"
    let placeId: String
    let name: String
    let lat: Double
    let lng: Double
    let distanceMeters: Int?
    let category: String?
    let photos: [APIGooglePhoto]
    /// Ficha del lugar en Google Maps (la "foto de origen").
    let googleMapsUrl: String?
}

struct APIDiscoverResponse: Decodable {
    let radiusM: Int?
    let items: [APIDiscoverItem]
}

struct APIPlaceCard: Codable, Identifiable, Hashable {
    static func == (lhs: APIPlaceCard, rhs: APIPlaceCard) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    let id: String
    let name: String
    /// Con esto se puede pedirle a RouteStore la guía completa del destino y
    /// reutilizar TripDetailView (el mapa con "Recomendado por la comunidad")
    /// en vez de un mapa nuevo.
    let destinationId: String?
    let destinationName: String?
    let lat: Double?
    let lng: Double?
    /// Distancia que calculó place_cards_by_distance al pedir la lista — la
    /// misma que decidió el orden. nil en las vías que no ordenan por cercanía.
    var distanceMeters: Int?
    let coverUrl: String?
    let coverUrls: [String]?
    /// Las mismas fotos que coverUrls, cada una con quien la subió. Solo lo
    /// manda /feed/place-shares; opcional para no romper el cache viejo.
    let coverPhotos: [APIPlaceCoverPhoto]?
    /// Quién documentó la foto de portada — "Recomendado por {nombre}" en el
    /// carrusel de exploración.
    let coverAuthorName: String?
    let coverAuthorAvatarUrl: String?
    /// Nombre de la categoría del spot ("Alojamiento", "Café"…). Viene del
    /// catálogo curado, no de las categorías de ayuda: dice qué ES el lugar.
    let category: String?
    let photoCount: Int
    let isNew: Bool
    let buddyCount: Int
    let buddies: [APIPlaceBuddy]

    /// "approved" | "pending". place_cards_by_traveler ya lo manda; sin este
    /// campo el perfil no podía distinguir un lugar propuesto que todavía
    /// espera revisión. Con valor por defecto para no romper a quien construye
    /// la card a mano.
    var status: String? = nil
    var isPendingApproval: Bool { status == "pending" }

    /// true si el lugar tiene vínculo con Google Maps Y el servidor tiene las fotos
    /// de Google encendidas. Solo habilita un botón: no cambia ni el orden ni las
    /// fotos de la comunidad. nil/false en cache viejo y con la función apagada.
    var googlePhotosAvailable: Bool? = nil
    /// Place ID de Google del lugar, si está vinculado. Solo llega con el
    /// descubrimiento disponible. Sirve para UNA cosa: descartar, por coincidencia
    /// EXACTA, la tarjeta de Google que esta tarjeta de la comunidad ya representa.
    var googlePlaceId: String? = nil
    /// Entrega en este destino aunque su lugar esté en otro (cobertura del
    /// negocio, Keyla 22 Nov 2026). La tarjeta dice "A domicilio" y no la distancia.
    var delivers: Bool? = nil
    /// Negocio sin local físico: se abre el panel sin mapa, con "Pedir por chat".
    var noPlace: Bool? = nil
    /// Solo en /users/:id/shares: cuántas veces publicó en este lugar y su
    /// frase más reciente (tablero «Tu perfil rediseñado», 13 Dic 2026).
    var visitCount: Int? = nil
    var recommendationText: String? = nil

    var photoLabel: String { "\(photoCount) foto\(photoCount == 1 ? "" : "s")" }

    /// "6 buddies en Villa Rica" — nombrar el destino evita dar a entender que
    /// esos buddies están dentro del local.
    var buddyLabel: String? {
        guard buddyCount > 0 else { return nil }
        let noun = buddyCount == 1 ? "buddy" : "buddies"
        if let destinationName { return "\(buddyCount) \(noun) en \(destinationName)" }
        return "\(buddyCount) \(noun)"
    }
}

struct APIPlaceCardsResponse: Decodable {
    let items: [APIPlaceCard]
}

/// Una visita al lugar: las fotos que UNA persona subió en UNA ocasión. La
/// galería es una tarjeta por visita, no un montón de fotos sueltas — así se
/// ve quién estuvo y cuándo.
struct APIPlaceVisit: Decodable, Identifiable {
    let journeyId: String
    let travelerId: String?
    let traveler: APIVisitAuthor?
    let isBuddy: Bool?
    let placeName: String?
    let createdAt: Date?
    let photos: [String]
    /// Las mismas fotos, con su página. Opcional porque el server viejo no la
    /// manda: sin ella la galería se ve igual, solo que no se puede borrar.
    let photoPages: [APIPlacePhoto]?

    var id: String { journeyId }
}

/// Una foto del memoir con su identidad.
///
/// clientPageId es el UUID de la página en el libro del cliente y no cambia
/// nunca; pageIndex sí se mueve al reordenar o al filtrarse una página vacía al
/// publicar. Es opcional porque las filas escritas antes de la migración no lo
/// tienen: esas se pueden ver, pero no borrar por identidad.
struct APIPlacePhoto: Decodable, Identifiable, Hashable {
    let url: String
    let pageIndex: Int
    let clientPageId: String?

    var id: String { "\(url)#\(pageIndex)" }
}

struct APIVisitAuthor: Decodable {
    let fullName: String?
    let avatarUrl: String?
}

struct APIPlaceGallery: Decodable {
    let visits: [APIPlaceVisit]
    let totalPhotos: Int
    let buddyCount: Int
    let travelerCount: Int
    let hasMore: Bool
}

// Página del feed "Historias de viajeros" (cursor pagination)
struct FeedPage: Decodable {
    let items: [APIJourney]
    let nextCursor: String?
    let hasMore: Bool
}

// Ayuda recién completada (comunidad viva)
struct APIRecentHelp: Decodable, Identifiable {
    let id: String
    let completedAt: Date?
    let buddy: APIUserRef?
}

// Pulso global de la red — GET /community/pulse
// type: "traveling" (viajeros con trip activo ahora) | "helped" (ayuda
// completada) | "ready" (buddies disponibles). El cliente arma la frase.
struct APIPulseItem: Decodable, Identifiable {
    let type: String
    let city: String
    let count: Int?
    let at: Date?
    /// Enum crudo de help_request.category — el texto lo arma la vista.
    let category: String?
    /// El id del buddy que ayudó — lo manda /community/pulse junto al nombre.
    /// Sin él la fila nombra a alguien que no se puede abrir, así que el toque
    /// solo navega cuando viene.
    let buddyId: String?
    let buddyName: String?
    let buddyAvatarUrl: String?
    var id: String { "\(type)-\(city)-\(at?.timeIntervalSince1970 ?? 0)" }
}

struct APIPulseResponse: Decodable {
    let items: [APIPulseItem]
}

struct APIUserRef: Decodable {
    let id: String?
    let fullName: String?
    let avatarUrl: String?
}

struct APIJourneyPage: Decodable, Identifiable {
    let id: String
    let pageIndex: Int
    let thumbnailUrl: String
}

struct APIJourneyPlace: Decodable, Identifiable {
    let id: String
    let journeyId: String?
    let placeId: String?
    let collected: Bool
    let collectedAt: Date?
    let photoUrl: String?
    let note: String?
    let place: APIPlace?
}

// MARK: User

struct APIUser: Decodable, Identifiable {
    let id: String
    var fullName: String?
    var avatarUrl: String?
    let role: String?
    let nationality: String?
    let languages: [String]?
    var bio: String?
    let memberSince: Date?
    let buddyProfile: APIBuddyProfile?
}

struct APIBuddyProfile: Decodable {
    let destinationId: String?
    let specialties: [String]?
    let isAvailable: Bool
    let ratingAvg: Double?
    let ratingCount: Int?
    let totalHelps: Int?
    let destination: APIDestinationRef?
}

struct APIBuddyMe: Decodable {
    let isBuddy: Bool
    let profile: APIBuddyMeProfile?
}

struct APIBuddyMeProfile: Decodable {
    let id: String
    let isAvailable: Bool
    let specialties: [String]?
    let totalHelps: Int?
    let ratingAvg: Double?
    let ratingCount: Int?
    let offersAccepted: Int?
    let verificationStatus: String?
    let destinationIds: [String]?
    let activeZoneIds: [String]?
    let placeIds: [String]?
    let destination: APIDestinationRef?
}

// MARK: Matching

struct APIHelpRequest: Decodable, Identifiable {
    let id: String
    let travelerId: String
    let destinationId: String?
    let category: String
    let description: String?
    let arrivalAt: Date?
    let isActive: Bool
    let createdAt: Date?
    let users: APIUserRef?
    let destination: APIDestinationRef?

    // Solo presentes en GET /matching/requests/for-buddy — metadata de
    // "Solicitudes de ayuda" (respaldo comunitario con ventana de exclusividad).
    let candidateCount: Int?
    let isPriorityForMe: Bool?
    let isCommunityUnlocked: Bool?
    let communityUnlocksIn: Int?
    let offerSecondsRemaining: Int?
}

struct APIMatch: Decodable, Identifiable {
    let id: String
    let requestId: String
    let travelerId: String
    let buddyId: String
    let status: String
    let matchedAt: Date?
    let completedAt: Date?
    let createdAt: Date?
    let traveler: APIUserRef?
    let buddy: APIUserRef?
    /// Anotado por el backend: ¿ya existe encuesta de cierre para este match?
    let feedbackSubmitted: Bool?
    /// El backend siempre lo manda en /matching/matches. Trae el destino, que
    /// es lo que deja saber DESDE DÓNDE piden ayuda — un buddy puede estar
    /// atendiendo varios lugares a la vez y sin esto las conversaciones son
    /// indistinguibles.
    let helpRequest: MatchHelpRequest?

    struct MatchHelpRequest: Decodable {
        let category: String?
        let description: String?
        let destination: APIDestinationRef?
    }
}

// MARK: Buddy Offer (matching_queue entry directed at this buddy)

struct APIBuddyOffer: Decodable, Identifiable {
    let id: String
    let requestId: String
    let helpRequest: OfferRequest?

    struct OfferRequest: Decodable {
        let id: String
        let category: String?
        let description: String?
        let arrivalAt: Date?
        let destination: APIDestinationRef?
        let users: APIUserRef?  // traveler
    }
}

// MARK: Matching Status (polling endpoint)

struct APIMatchingStatus: Decodable {
    let status: String      // "waiting" | "searching" | "matched" | "failed" | "cancelled" | "none"
    let position: Int?      // candidato actual (1-based), solo cuando searching
    let total: Int?         // total de candidatos, solo cuando searching
    let buddy: APIUserRef?  // solo cuando status == "matched"
}

// MARK: Message

struct APIMessage: Decodable, Identifiable {
    let id: String
    let matchId: String?
    let senderId: String?
    let type: String?
    let content: String?
    let audioUrl: String?
    let imageUrl: String?
    let readAt: Date?
    let createdAt: Date?
    let users: APIUserRef?
}
