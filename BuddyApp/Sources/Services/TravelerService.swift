import Foundation
import Security
import UIKit

// MARK: – TRAVELER SERVICE
// Manages the guest/verified Traveler session.
// A Traveler is created lazily on the first meaningful action (request help,
// create trip, etc.). Never created on app launch.
//
// Storage layout:
//   Keychain:     buddy.traveler.secret   — 64-char hex, never leaves the device
//   UserDefaults: buddy.traveler.id       — UUID
//   Keychain (SecureStore): buddy.traveler.token — short-lived JWT (15 min)
//                 buddy.traveler.status   — "guest" | "verified"

// MARK: – RefreshCoalescer
//
// Une en una sola llamada de red los refreshes de token concurrentes.
//
// El problema que resuelve: al arrancar, la app lanza todas sus peticiones a
// la vez. Si el JWT ha caducado, TODAS reciben 401 a la vez y cada una pide
// su propio refresh. En los logs de Heroku del 2026-09-05 se vieron tres
// POST /v1/travelers/refresh idénticos en 1,3 s (564 + 292 + 576 ms) — dos
// de ellos puro desperdicio, y una carrera real: con rotación de token, el
// último refresh en llegar invalida los tokens que emitieron los otros.
//
// Por qué un actor y no un `Task?` en la clase: el intento anterior guardaba
// la tarea en una propiedad de una clase no aislada. Entre leer la propiedad
// (nil) y asignarla, varios hilos entran a la vez, todos ven nil y todos
// crean su tarea. El actor serializa ese leer-y-asignar, que es justamente
// lo que hacía falta.
//
// Vive en este fichero y no en el suyo propio a propósito: BuddyApp.xcodeproj
// lista los ficheros uno a uno (sin grupos sincronizados), así que un .swift
// nuevo en disco no entra en el target hasta añadirlo a mano en Xcode — y
// mientras tanto el build falla con "Cannot find 'RefreshCoalescer' in scope".
// Al lado de su único uso real no molesta. Si algún día el proyecto pasa a
// carpetas sincronizadas, se puede volver a separar.
actor RefreshCoalescer {

    private var inFlight: Task<String, Error>?

    /// Ejecuta `operation`, o se engancha a la que ya esté corriendo.
    /// Todos los que esperan reciben el mismo resultado — o el mismo error.
    func run(_ operation: @escaping () async throws -> String) async throws -> String {
        // Ya hay una en vuelo: esperar a esa. Ojo, sin `defer` aquí — quien
        // limpia `inFlight` es el que la creó, no los que se enganchan.
        if let inFlight {
            return try await inFlight.value
        }

        let task = Task { try await operation() }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }
}

final class TravelerService {
    static let shared = TravelerService()

    // Dependencias inyectables para las pruebas (BuddyAppTests/TravelerServiceTests).
    // La app usa siempre los valores por defecto: mismo comportamiento que antes.
    private let defaults: UserDefaults
    private let store: SecureStore
    private let session: URLSession
    /// nil en la app (consultas del Keychain idénticas a antes); en pruebas,
    /// un servicio propio para no tocar los secretos reales.
    private let keychainService: String?
    /// Camino de refresh de una cuenta verificada (sin secret).
    private let verifiedRefresh: () async -> Bool

    init(defaults: UserDefaults = .standard,
         store: SecureStore = .shared,
         session: URLSession = .shared,
         keychainService: String? = nil,
         verifiedRefresh: (() async -> Bool)? = nil) {
        self.defaults = defaults
        self.store = store
        self.session = session
        self.keychainService = keychainService
        self.verifiedRefresh = verifiedRefresh ?? { await AuthService.shared.tryRefresh() }
    }

    private func kc(_ query: [String: Any]) -> [String: Any] {
        guard let keychainService else { return query }
        var q = query
        q[kSecAttrService as String] = keychainService
        return q
    }

    private let coreURL    = "https://buddy-core-504b393f8333.herokuapp.com/v1/travelers"

    /// Expuesto para AuthService: /auth/social lo necesita para crear la
    /// sesión de refresh device-bound del usuario verified.
    var currentDeviceId: String { deviceId }

    private lazy var deviceId: String = {
        let key = "buddy.device.id"
        if let saved = defaults.string(forKey: key) { return saved }
        // Prefer identifierForVendor (stable across launches), fall back to random UUID
        let id = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        defaults.set(id, forKey: key)
        return id
    }()

    // MARK: – Public state

    var travelerId: String? { defaults.string(forKey: "buddy.traveler.id") }
    var token: String?      { store.string(.travelerToken) }
    var status: String      { defaults.string(forKey: "buddy.traveler.status") ?? "guest" }
    var isGuest: Bool       { travelerId != nil && status == "guest" }
    var isVerified: Bool    { status == "verified" }
    var hasSession: Bool    { travelerId != nil }

    // MARK: – Lazy init (called on first meaningful action)

    /// Ensures a Traveler session exists. If none exists, creates one via /travelers/init.
    /// If one exists but the token is expired, refreshes it silently.
    /// Returns the valid JWT to use in Authorization headers.
    @discardableResult
    func ensureSession() async throws -> String {
        dlog("🧳 [TravelerService.ensureSession] hasSession=\(hasSession) travelerId=\(travelerId?.prefix(8) ?? "NIL")")
        // Already have a traveler — just ensure the token is fresh
        if let tid = travelerId {
            // Instalaciones anteriores a este cambio no tenían el estado en el
            // Keychain: se completa mientras la sesión sigue viva, para que un
            // reinstalar posterior restaure la cuenta como verificada.
            if isVerified, loadStatusFromKeychain() == nil {
                saveTravelerIdToKeychain(tid)
                saveStatusToKeychain("verified")
                dlog("🔐 [TravelerService] estado verified copiado al Keychain")
            }
            return try await refreshIfNeeded(travelerId: tid)
        }
        // Cuenta verificada cuya sesión expiró: se espera a que el usuario vuelva
        // a iniciar sesión. Crear un guest aquí es lo que hacía "desaparecer"
        // viajes y perfil tras reinstalar.
        if needsReauth {
            dlog("🔒 [TravelerService.ensureSession] cuenta verificada esperando login — no se crea guest")
            throw TravelerError.sessionExpired
        }
        // UserDefaults was wiped but Keychain may still have the identity
        if let restoredId = loadTravelerIdFromKeychain() {
            // El estado viaja con el ID en el Keychain. Antes se restauraba
            // SIEMPRE como "guest", y una cuenta verificada terminaba borrada y
            // reemplazada por un guest nuevo al primer refresh fallido.
            let restoredStatus = loadStatusFromKeychain() ?? "guest"
            dlog("🧳 [TravelerService.ensureSession] → restored traveler_id from Keychain: \(restoredId.prefix(8))… status=\(restoredStatus)")
            defaults.set(restoredId,     forKey: "buddy.traveler.id")
            defaults.set(restoredStatus, forKey: "buddy.traveler.status")
            do {
                return try await refreshIfNeeded(travelerId: restoredId)
            } catch {
                if restoredStatus == "verified" {
                    // Fallo de autenticación ≠ creación de cuenta.
                    dlog("🔒 [TravelerService.ensureSession] restore de cuenta verificada falló (\(error)) — se pide login, no se crea guest")
                    expireSession()
                    throw TravelerError.sessionExpired
                }
                dlog("⚠️ [TravelerService.ensureSession] Keychain restore (guest) failed, creating new session: \(error)")
                clearSession()
            }
        }
        // First meaningful action: create a new guest traveler
        dlog("🧳 [TravelerService.ensureSession] → no session found, calling /travelers/init")
        // Al primer arranque varias lecturas llegan aquí a la vez: un solo
        // /travelers/init para todas (si no, se creaban varios guests).
        return try await guestCoalescer.run { [self] in
            if let tid = travelerId { return try await refreshIfNeeded(travelerId: tid) }
            return try await createGuestSession()
        }
    }
    private let guestCoalescer = RefreshCoalescer()

    // MARK: – Create guest session

    private func createGuestSession() async throws -> String {
        // Última barrera: ningún camino crea un guest encima de una cuenta
        // verificada que solo necesita volver a iniciar sesión.
        if needsReauth || loadStatusFromKeychain() == "verified" {
            dlog("🔒 [TravelerService] createGuestSession bloqueado — hay una cuenta verificada guardada")
            throw TravelerError.sessionExpired
        }
        dlog("🧳 [TravelerService] POST /travelers/init → device_id=\(deviceId.prefix(8))…")
        let url = URL(string: "\(coreURL)/init")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["device_id": deviceId])

        let (data, response) = try await session.data(for: req)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        dlog("🧳 [TravelerService] /travelers/init → statusCode=\(statusCode) bytes=\(data.count)")
        // 409 account_requires_auth: este device tiene una cuenta VERIFICADA viva.
        // /init no la autentica ni crea un guest encima; se pide login.
        if statusCode == 409 {
            dlog("🔒 [TravelerService] /travelers/init → cuenta verificada en este device — se pide login, no se crea guest")
            needsReauth = true
            await MainActor.run {
                NotificationCenter.default.post(name: .sessionExpired, object: nil)
            }
            throw TravelerError.sessionExpired
        }
        guard (200...299).contains(statusCode),
              let json  = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tid   = json["traveler_id"] as? String,
              let token = json["token"]       as? String
        else {
            let body = String(data: data, encoding: .utf8) ?? ""
            dlog("❌ [TravelerService] /travelers/init FAILED status=\(statusCode) body=\(body)")
            throw TravelerError.initFailed(body)
        }

        // Persist — secret only present on first creation; on idempotent returns it's omitted
        defaults.set(tid,     forKey: "buddy.traveler.id")
        store.set(token, .travelerToken)
        defaults.set("guest", forKey: "buddy.traveler.status")
        saveStatusToKeychain("guest")
        if let secret = json["secret"] as? String { saveSecretToKeychain(secret) }
        saveTravelerIdToKeychain(tid)

        dlog("✅ [TravelerService] guest created → \(tid) (persisted)")
        dlog("✅ [TravelerService] Session.hasSession is now: \(travelerId != nil)")
        return token
    }

    // MARK: – Refresh token

    private func refreshIfNeeded(travelerId: String) async throws -> String {
        if let t = token, !t.isEmpty, !jwtExpiresSoon(t) { return t }
        return try await forceRefresh(travelerId: travelerId)
    }

    // Returns true if the JWT is missing, malformed, or expires within 5 minutes.
    private func jwtExpiresSoon(_ token: String) -> Bool {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return true }
        var b64 = String(parts[1])
        let rem = b64.count % 4
        if rem != 0 { b64 += String(repeating: "=", count: 4 - rem) }
        guard let data = Data(base64Encoded: b64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp  = json["exp"] as? TimeInterval
        else { return true }
        return Date(timeIntervalSince1970: exp).timeIntervalSinceNow < 300 // 5 min buffer
    }

    /// Segundos que le quedan al JWT, o nil si no se puede leer (anon key,
    /// token mal formado). nil NO es "vencido": deja que el 401 decida.
    private func jwtSecondsRemaining(_ token: String) -> TimeInterval? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var b64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp  = json["exp"] as? TimeInterval
        else { return nil }
        return Date(timeIntervalSince1970: exp).timeIntervalSinceNow
    }

    /// Renueva el JWT ANTES de mandar una petición protegida si ya venció o
    /// vence en menos de `margin` segundos. El JWT vive 15 min: al abrir la app
    /// tras un rato, todas las peticiones del Home salían con el token viejo,
    /// recibían 401 a la vez y se repetían tras el refresh (~2.5 s perdidos).
    /// Pasa por forceRefresh, así que las peticiones concurrentes comparten UN
    /// solo refresh. Nunca lanza: si falla, la petición sale igual y el camino
    /// del 401 sigue siendo la red de seguridad.
    func refreshTokenIfExpiring(margin: TimeInterval = 120) async {
        guard let tid = travelerId, let t = token, !t.isEmpty,
              let restante = jwtSecondsRemaining(t), restante < margin else { return }
        dlog("🔑 [TravelerService] JWT vence en \(Int(max(restante, 0)))s — renuevo antes de pedir")
        _ = try? await forceRefresh(travelerId: tid)
    }

    // Punto único de refresh del traveler. Todos los caminos que renuevan el
    // JWT pasan por aquí (APIClient en el 401, el bucle SSE de ConexionesView
    // y validateSession al arrancar), así que coalescer aquí los cubre a los
    // tres sin tocar ningún sitio de llamada.
    private let coalescer = RefreshCoalescer()

    func forceRefresh(travelerId: String) async throws -> String {
        try await coalescer.run { [self] in
            try await performForceRefresh(travelerId: travelerId)
        }
    }

    private func performForceRefresh(travelerId: String) async throws -> String {
        // Verified users (OTP/Apple) have no secret — they refresh via the
        // Supabase token path, which now returns a fresh traveler_token.
        let hasSecret = loadSecretFromKeychain() != nil
        dlog("🔑 [TravelerService] forceRefresh → travelerId=\(travelerId.prefix(8)) hasSecret=\(hasSecret) path=\(hasSecret ? "guest/secret" : "verified/supabase")")
        guard let secret = loadSecretFromKeychain() else {
            let ok = await verifiedRefresh()
            guard ok, let t = token, !t.isEmpty else {
                // Both refresh paths exhausted — wipe stored session so
                // Session.hasSession becomes false and the retry loop stops.
                dlog("🔒 [TravelerService] verified refresh failed — sesión expirada, se pide login")
                expireSession()
                throw TravelerError.sessionExpired
            }
            return t
        }

        let url = URL(string: "\(coreURL)/refresh")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "traveler_id": travelerId,
            "secret":      secret,
            "device_id":   deviceId
        ])

        let (data, response) = try await session.data(for: req)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0

        guard (200...299).contains(statusCode),
              let json  = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["token"] as? String
        else {
            if statusCode == 401 {
                // Guest secret rejected — session permanently expired.
                dlog("🔒 [TravelerService] refresh 401 — sesión expirada")
                expireSession()
                throw TravelerError.sessionExpired
            }
            throw TravelerError.refreshFailed(String(data: data, encoding: .utf8) ?? "")
        }

        if let newStatus = json["status"] as? String {
            defaults.set(newStatus, forKey: "buddy.traveler.status")
            saveStatusToKeychain(newStatus)
        }
        store.set(token, .travelerToken)
        dlog("🔄 [TravelerService] token refreshed → \(travelerId)")
        return token
    }

    // MARK: – Hydrate (called by AuthService after OTP/Apple authentication)
    // Persists the Traveler identity resolved by the backend at auth time.
    // No secret involved — verified users refresh via the Supabase token path.

    func hydrate(travelerId: String, token: String, status: String = "verified", secret: String? = nil) {
        defaults.set(travelerId, forKey: "buddy.traveler.id")
        store.set(token, .travelerToken)
        defaults.set(status,     forKey: "buddy.traveler.status")
        saveTravelerIdToKeychain(travelerId)
        saveStatusToKeychain(status)
        needsReauth = false
        if let secret {
            // /auth/social ahora entrega un secret de refresh device-bound:
            // el usuario verified renueva su JWT en silencio vía /travelers/refresh,
            // igual que un guest — la sesión persiste indefinidamente.
            saveSecretToKeychain(secret)
            dlog("✅ [TravelerService] hydrated → \(travelerId) status=\(status) (refresh secret saved)")
        } else {
            // Sin secret (backend antiguo o error al crear la sesión): borrar el del
            // guest anterior para que forceRefresh no lo use contra el nuevo traveler_id.
            deleteSecretFromKeychain()
            dlog("✅ [TravelerService] hydrated → \(travelerId) status=\(status) (secret cleared)")
        }
    }

    // MARK: – Upgrade: Guest → Verified (legacy — kept for Apple Sign In path)

    func markVerified(fullName: String?, phone: String?) {
        defaults.set("verified", forKey: "buddy.traveler.status")
        saveStatusToKeychain("verified")
        dlog("✅ [TravelerService] traveler upgraded to verified")
    }

    // MARK: – Clear (logout / reset)

    /// Avisa al servidor que este dispositivo cerró sesión: revoca la sesión
    /// device-bound, borra su push token y saca al buddy del pool de
    /// disponibles. Sin esto el logout era solo local y la cuenta seguía con
    /// `is_available = true`, así que el waterfall la seguía eligiendo como
    /// buddy aunque no hubiera nadie dentro de la app.
    ///
    /// El JWT llega por parámetro a propósito: `signOut()` borra el
    /// almacenamiento local de inmediato, así que ya no se puede leer de ahí.
    func logoutRemote(token: String, deviceId: String, pushToken: String?) async {
        guard let url = URL(string: "\(coreURL)/logout") else { return }
        var req = URLRequest(url: url)
        req.httpMethod      = "POST"
        req.timeoutInterval = 8   // el logout local no debe quedar colgado de la red
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)",  forHTTPHeaderField: "Authorization")

        var body: [String: Any] = ["device_id": deviceId]
        if let pushToken { body["push_token"] = pushToken }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (_, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            dlog("🚪 [TravelerService.logoutRemote] → \(code)")
        } catch {
            dlog("🚪 [TravelerService.logoutRemote] ⚠️ \(error.localizedDescription)")
        }
    }

    /// Borrado COMPLETO (cerrar sesión a propósito). Para un token que no se
    /// pudo renovar se usa expireSession(), que no pierde la cuenta.
    func clearSession() {
        let hadId = travelerId?.prefix(8) ?? "NIL"
        defaults.removeObject(forKey: "buddy.traveler.id")
        store.remove(.travelerToken)
        defaults.removeObject(forKey: "buddy.traveler.status")
        deleteSecretFromKeychain()
        deleteTravelerIdFromKeychain()
        deleteStatusFromKeychain()
        needsReauth = false
        dlog("🧹 [TravelerService] session cleared — was traveler_id=\(hadId)… (UserDefaults + Keychain)")
    }

    /// La cuenta verificada guardada necesita volver a iniciar sesión.
    var needsReauth: Bool {
        get { defaults.bool(forKey: "buddy.traveler.needsReauth") }
        set { defaults.set(newValue, forKey: "buddy.traveler.needsReauth") }
    }

    /// Token que no se pudo renovar. Un guest se borra entero (no hay nada que
    /// recuperar). Una cuenta VERIFICADA conserva su ID y estado en el Keychain
    /// y queda marcada para pedir login: nunca se convierte en guest.
    func expireSession() {
        let keychainStatus = loadStatusFromKeychain() ?? defaults.string(forKey: "buddy.traveler.status")
        guard keychainStatus == "verified" else { clearSession(); return }
        let id = (travelerId ?? loadTravelerIdFromKeychain())?.prefix(8) ?? "NIL"
        defaults.removeObject(forKey: "buddy.traveler.id")
        store.remove(.travelerToken)
        defaults.removeObject(forKey: "buddy.traveler.status")
        deleteSecretFromKeychain()   // rechazado por el servidor: ya no sirve
        needsReauth = true
        dlog("🔒 [TravelerService] sesión verificada expirada — cuenta \(id)… conservada, se pide login")
    }

    // MARK: – Keychain helpers

    private let keychainStatusKey = "com.buddyapp.traveler.status"

    private func saveStatusToKeychain(_ status: String) {
        guard let data = status.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String:          kSecClassGenericPassword,
            kSecAttrAccount as String:    keychainStatusKey,
            kSecValueData as String:      data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        SecItemDelete(kc(query) as CFDictionary)
        SecItemAdd(kc(query) as CFDictionary, nil)
    }

    private func loadStatusFromKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrAccount as String: keychainStatusKey,
            kSecReturnData as String:  true,
            kSecMatchLimit as String:  kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(kc(query) as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func deleteStatusFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrAccount as String: keychainStatusKey
        ]
        SecItemDelete(kc(query) as CFDictionary)
    }

    private let keychainKey   = "com.buddyapp.traveler.secret"
    private let keychainIdKey = "com.buddyapp.traveler.id"

    private func saveTravelerIdToKeychain(_ id: String) {
        guard let data = id.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String:          kSecClassGenericPassword,
            kSecAttrAccount as String:    keychainIdKey,
            kSecValueData as String:      data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        SecItemDelete(kc(query) as CFDictionary)
        SecItemAdd(kc(query) as CFDictionary, nil)
    }

    private func loadTravelerIdFromKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrAccount as String: keychainIdKey,
            kSecReturnData as String:  true,
            kSecMatchLimit as String:  kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(kc(query) as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let id = String(data: data, encoding: .utf8) else { return nil }
        return id
    }

    private func deleteTravelerIdFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrAccount as String: keychainIdKey
        ]
        SecItemDelete(kc(query) as CFDictionary)
    }

    private func saveSecretToKeychain(_ secret: String) {
        guard let data = secret.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrAccount as String: keychainKey,
            kSecValueData as String:   data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        SecItemDelete(kc(query) as CFDictionary)
        SecItemAdd(kc(query) as CFDictionary, nil)
    }

    private func loadSecretFromKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrAccount as String: keychainKey,
            kSecReturnData as String:  true,
            kSecMatchLimit as String:  kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(kc(query) as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let secret = String(data: data, encoding: .utf8) else { return nil }
        return secret
    }

    private func deleteSecretFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrAccount as String: keychainKey
        ]
        SecItemDelete(kc(query) as CFDictionary)
    }
}

// MARK: – Session
// Single access point for Traveler-first identity.
// When the legacy Supabase path is removed, only this block changes.

enum Session {
    static var travelerId: String? {
        TravelerService.shared.travelerId
        // No fallback to AuthService.shared.userId — auth UUID ≠ traveler UUID.
        // If nil here, TravelerService was never hydrated; hydration happens at
        // authentication time (verifyOTP/tryRefresh) so this should never be nil
        // while the app is in an authenticated state.
    }
    static var token: String? {
        TravelerService.shared.token
    }
    static var hasSession: Bool {
        TravelerService.shared.hasSession
    }
    static var isVerified: Bool {
        TravelerService.shared.isVerified
    }
}

// MARK: – Errors

enum TravelerError: LocalizedError {
    case initFailed(String)
    case refreshFailed(String)
    case sessionExpired
    case noSecret

    var errorDescription: String? {
        switch self {
        case .initFailed(let m):   return "No se pudo crear la sesión. \(m)"
        case .refreshFailed(let m): return "No se pudo renovar la sesión. \(m)"
        case .sessionExpired:      return "Sesión expirada. Recupérala con tu teléfono."
        case .noSecret:            return "Secret no encontrado en Keychain."
        }
    }
}
