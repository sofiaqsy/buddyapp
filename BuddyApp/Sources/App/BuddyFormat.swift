import Foundation

/// Formatos compartidos (fechas, tiempos relativos y precios).
///
/// Antes cada pantalla creaba su propio `DateFormatter` en cada render; crear
/// uno es caro y los formatos se repetían. Acá viven una sola vez, con
/// exactamente los mismos patrones y textos que ya mostraba la app.
enum BuddyFormat {

    // MARK: Fechas (cacheadas)

    private static func esPE(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_PE")
        f.dateFormat = format
        return f
    }

    private static func plain(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.dateFormat = format
        return f
    }

    /// "noviembre 2026"
    static let monthYear = esPE("MMMM yyyy")
    /// "nov. 2026"
    static let shortMonthYear = esPE("MMM yyyy")
    /// "2 dic. 2026"
    static let dayMonthYear = esPE("d MMM yyyy")
    /// "2 dic."
    static let dayShortMonth = esPE("d MMM")
    /// "2 de dic."
    static let dayDeShortMonth = esPE("d 'de' MMM")
    /// "2 de diciembre"
    static let dayDeMonth = esPE("d 'de' MMMM")
    /// "miércoles · 2 de diciembre"
    static let weekdayDotDayDeMonth = esPE("EEEE · d 'de' MMMM")
    /// "miércoles, 2 de diciembre"
    static let weekdayCommaDayDeMonth = esPE("EEEE, d 'de' MMMM")
    /// "miércoles"
    static let weekday = esPE("EEEE")
    /// "14:05" (es_PE)
    static let hourMinuteES = esPE("HH:mm")
    /// "14:05" (locale del sistema, como antes)
    static let hourMinute = plain("HH:mm")
    /// "2026-12-02" (parser de fechas del backend, locale del sistema, como antes)
    static let isoDay = plain("yyyy-MM-dd")

    /// ISO 8601 del backend: primero con fracción de segundos, luego sin ella.
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    static func parseISO(_ iso: String) -> Date? {
        isoFractional.date(from: iso) ?? isoPlain.date(from: iso)
    }

    // MARK: Tiempos relativos
    // Tres textos distintos a propósito: cada pantalla dice el tiempo a su
    // manera. Se mantienen separados para no cambiar ningún texto visible.

    /// Inicio ("ayuda recién terminada"): "hace un momento", "hace 5 min", "hace 2 h", "hace 3 d".
    static func timeAgo(_ date: Date?, now: Date = Date()) -> String {
        guard let d = date else { return "recién" }
        let s = max(0, now.timeIntervalSince(d))
        if s < 90    { return "hace un momento" }
        if s < 3600  { return "hace \(Int(s / 60)) min" }
        if s < 86400 { return "hace \(Int(s / 3600)) h" }
        return "hace \(Int(s / 86400)) d"
    }

    /// Conexiones: "Llega hoy", "Llega mañana", "En N días".
    static func arrival(_ date: Date, now: Date = Date()) -> String {
        let days = Calendar.current.dateComponents([.day], from: now, to: date).day ?? 0
        switch days {
        case 0:  return "Llega hoy"
        case 1:  return "Llega mañana"
        default: return "En \(days) días"
        }
    }

    /// Comentarios: fecha ISO del backend → "Hoy", "Ayer", "Hace N días"…
    static func isoAgo(_ iso: String) -> String {
        RelativeAgo.text(parseISO(iso)) ?? ""
    }

    // MARK: Precios

    /// "S/ 25.90" y "S/ 20.00"
    static func price(_ v: Double) -> String {
        String(format: "S/ %.2f", v)
    }

    /// "S/ 20" si es entero, "S/ 25.90" si no: corto para tarjetas angostas.
    static func priceShort(_ v: Double) -> String {
        v.truncatingRemainder(dividingBy: 1) == 0 ? "S/ \(Int(v))" : price(v)
    }
}
