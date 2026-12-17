import SwiftUI

// Reservas · parte 1 (tableros «Tu negocio · pestaña Reservas», «Confirmadas» y «Pasadas»,
// Keyla 17 Dic 2026). Autos, asientos y «Viajó / No se presentó» vienen en las partes 2 y 3.

// MARK: – Reglas (sin pantalla, para probarlas)

/// Una salida: el mismo servicio, el mismo día y a la misma hora.
struct BookingDeparture: Identifiable, Equatable {
    let id: String
    let items: [BizBooking]
    var first: BizBooking { items[0] }
    var people: Int { items.reduce(0) { $0 + $1.people } }
}

enum BookingRules {
    enum Filter: String, CaseIterable { case pending, confirmed, past }

    /// Día de hoy en Perú: las reservas usan la hora del negocio, no la del teléfono.
    static func today(_ now: Date = Date()) -> String { limaDay.string(from: now) }

    static func filter(of b: BizBooking, today: String) -> Filter {
        switch b.status {
        case "pending", "proposed": return .pending
        // El día del servicio sigue en Confirmadas; al día siguiente pasa a Pasadas.
        case "confirmed": return b.date >= today ? .confirmed : .past
        default: return .past
        }
    }

    /// Las que esperan respuesta del negocio: el número naranja de la pestaña.
    static func toAnswer(_ all: [BizBooking]) -> Int { all.filter { $0.status == "pending" }.count }

    /// Agrupadas por salida. Dentro, por orden de llegada. Pasadas: la más reciente primero.
    static func departures(_ all: [BizBooking], _ f: Filter, today: String) -> [BookingDeparture] {
        let groups = Dictionary(grouping: all.filter { filter(of: $0, today: today) == f }) {
            [$0.date, $0.time, $0.productId ?? $0.serviceName, $0.routeTo ?? ""].joined(separator: "|")
        }
        let out = groups.map { BookingDeparture(id: $0.key, items: $0.value.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }) }
        return out.sorted { f == .past ? $0.id > $1.id : $0.id < $1.id }
    }

    /// «Sáb 19 dic, 9:00»
    static func when(_ date: String, _ time: String) -> String {
        guard let d = utcDay.date(from: date) else { return "\(date), \(time)" }
        let s = shortDay.string(from: d).replacingOccurrences(of: ".", with: "")
        return s.prefix(1).uppercased() + s.dropFirst() + ", " + shortTime(time)
    }
    /// Igual, en medio de una frase: «pidió sáb 19 dic, 9:00».
    static func whenInline(_ date: String, _ time: String) -> String {
        let s = when(date, time)
        return s.prefix(1).lowercased() + s.dropFirst()
    }
    /// «Sáb 19», como en la tarjeta del chat.
    static func dayText(_ date: String) -> String {
        guard let d = utcDay.date(from: date) else { return date }
        let s = weekdayNumber.string(from: d).replacingOccurrences(of: ".", with: "")
        return s.prefix(1).uppercased() + s.dropFirst()
    }
    static func shortTime(_ t: String) -> String { t.hasPrefix("0") ? String(t.dropFirst()) : t }
    static func month(_ date: String) -> String {
        utcDay.date(from: date).map { monthName.string(from: $0).uppercased() } ?? ""
    }
    static func people(_ n: Int) -> String { n == 1 ? "1 persona" : "\(n) personas" }

    /// Fecha y hora elegidas en la pantalla, sin depender del formato de 12 o 24 h del teléfono.
    static func isoDay(_ d: Date) -> String {
        let c = limaCalendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    static func isoTime(_ d: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
    static func clock(_ t: String?) -> Date? {
        let p = (t ?? "").split(separator: ":").compactMap { Int($0) }
        guard p.count == 2 else { return nil }
        return Calendar.current.date(bySettingHour: p[0], minute: p[1], second: 0, of: Date())
    }

    private static func make(_ format: String, _ zone: TimeZone, _ locale: String) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: locale); f.timeZone = zone; f.dateFormat = format
        return f
    }
    /// Los días de reserva son días de Lima, aunque el teléfono tenga otra zona horaria.
    static let limaCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: -5 * 3600)!; return c
    }()
    /// Mañana y los 13 días siguientes en Lima, cada uno al mediodía: así su nombre
    /// sale igual en cualquier zona horaria del teléfono.
    static func next14(from now: Date = Date()) -> [Date] {
        let today = limaCalendar.startOfDay(for: now)
        return (1...14).compactMap { limaCalendar.date(byAdding: .hour, value: $0 * 24 + 12, to: today) }
    }
    /// «Proponer horario» solo si cambia algo: ni lo que pidió el viajero ni lo último propuesto.
    static func isUnchanged(day: String, time: String, booking: BizBooking) -> Bool {
        (day == booking.date && time == booking.time)
            || (booking.proposedDate != nil && day == booking.proposedDate && time == (booking.proposedTime ?? booking.time))
    }
    private static let utc = TimeZone(secondsFromGMT: 0)!
    private static let limaDay = make("yyyy-MM-dd", TimeZone(secondsFromGMT: -5 * 3600)!, "en_US_POSIX")
    private static let utcDay = make("yyyy-MM-dd", utc, "en_US_POSIX")
    private static let shortDay = make("EEE d MMM", utc, "es_PE")
    private static let weekdayNumber = make("EEE d", utc, "es_PE")
    private static let monthName = make("MMMM", utc, "es_PE")
}

extension BizBooking {
    /// Estado en una palabra, igual en el chat y en la pestaña.
    func statusText(asBusiness: Bool) -> String {
        switch status {
        case "pending":   return asBusiness ? "Por confirmar" : "Esperando respuesta"
        case "proposed":  return "Otro horario propuesto"
        case "confirmed": return "Confirmada"
        case "cancelled": return "Cancelada"
        case "expired":   return "Vencida"
        default:          return ""
        }
    }
}

/// Mensaje para la persona: el del servidor si viene en español; si no, el de conexión.
func bookingErrorText(_ error: Error) -> String {
    if case APIError.server(let code, let msg) = error, (400..<500).contains(code), code != 401, !msg.isEmpty,
       !["Unknown error", "Route not found", "Not found", "Unauthorized"].contains(msg) { return msg }
    return "No pudimos guardar el cambio. Revisa tu conexión e intenta de nuevo."
}

// MARK: – Datos de la pestaña

@MainActor final class BusinessBookings: ObservableObject {
    @Published private(set) var items: [BizBooking] = []
    @Published private(set) var loaded = false
    @Published private(set) var failed = false
    private var farmId: String?
    /// Sube con cada cambio guardado: una lectura que empezó antes no lo pisa.
    private var changes = 0

    func load(farmId: String) async {
        if self.farmId != farmId { self.farmId = farmId; items = []; loaded = false; failed = false }
        let startedAt = changes
        do {
            let fresh = try await APIClient.shared.businessBookings(farmId: farmId)
            guard self.farmId == farmId else { return }   // cambió de cuenta mientras cargaba
            guard changes == startedAt else { return }     // traería el estado de antes del cambio
            items = fresh; loaded = true; failed = false
        } catch {
            guard self.farmId == farmId, !Task.isCancelled else { return }
            failed = true   // lo ya cargado se queda en pantalla
        }
    }
    func replace(_ b: BizBooking) {
        guard let i = items.firstIndex(where: { $0.id == b.id }) else { return }
        // La respuesta de un cambio no repite el nombre del viajero.
        var b = b; b.travelerName = b.travelerName ?? items[i].travelerName
        items[i] = b
        changes += 1
    }
}

// MARK: – Pestaña «Reservas»

struct BusinessBookingsTab: View {
    let farmId: String
    @ObservedObject var store: BusinessBookings
    @State private var filter = BookingRules.Filter.pending
    @State private var working: String?
    @State private var errorText: String?
    @State private var chat: BusinessChatTarget?
    @State private var proposing: BizBooking?

    private var today: String { BookingRules.today() }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Reservas").buddyFont(26, .heavy).tracking(-0.6).foregroundStyle(Color.verde900)
                    .accessibilityAddTraits(.isHeader)
                Text(caption).buddyFont(13).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 4)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    FilterPill(title: "Por confirmar", selected: filter == .pending, badge: BookingRules.toAnswer(store.items), height: 38) { filter = .pending }
                    FilterPill(title: "Confirmadas", selected: filter == .confirmed, height: 38) { filter = .confirmed }
                    FilterPill(title: "Pasadas", selected: filter == .past, height: 38) { filter = .past }
                }
                .padding(.horizontal, Spacing.edge)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -Spacing.edge)
            if let errorText {
                Text(errorText).buddyFont(13, .semibold).foregroundStyle(Color.errorRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
        }
        .navigationDestination(item: $chat) { t in BusinessChatView(target: t, pushed: true) }
        .navigationDestination(item: $proposing) { b in
            ProposeTimeView(booking: b) { store.replace($0) }
        }
        .onChange(of: chat == nil) { _, closed in if closed { Task { await store.load(farmId: farmId) } } }
        .onChange(of: filter) { _, _ in errorText = nil }
    }

    private var caption: String {
        switch filter {
        case .pending:   return "Agrupadas por salida: ves quién va el mismo día y a la misma hora."
        case .confirmed: return "Las que aceptaste, por salida."
        case .past:      return "Las de los últimos 3 meses, y las canceladas o vencidas."
        }
    }

    @ViewBuilder private var content: some View {
        let list = BookingRules.departures(store.items, filter, today: today)
        if !store.loaded && store.failed {
            VStack(spacing: 12) {
                Text("No pudimos cargar tus reservas.").buddyFont(15).foregroundStyle(Color.inkMuted)
                Button { Task { await store.load(farmId: farmId) } } label: {
                    Text("Reintentar").buddyFont(15, .bold).foregroundStyle(Color.verde900)
                        .padding(.horizontal, 20).frame(height: 44).background(Color.white, in: Capsule())
                }
                .buttonStyle(.pressable)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 24)
        } else if !store.loaded {
            ForEach(0..<2, id: \.self) { _ in SkeletonBox(cornerRadius: 20).frame(height: 150) }
        } else if list.isEmpty {
            Text(emptyText).buddyFont(15).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity).padding(.vertical, 28).padding(.horizontal, 16)
        } else {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, d in
                let month = BookingRules.month(d.first.date)
                if filter == .past, i == 0 || month != BookingRules.month(list[i - 1].first.date) {
                    Text(month).buddyFont(12, .bold).tracking(1).foregroundStyle(Color.inkMuted)
                        .accessibilityAddTraits(.isHeader)
                }
                departureCard(d)
            }
            Text(filter == .confirmed
                 ? "Si no puedes cumplir una reserva confirmada, avísale al cliente por el chat."
                 : "El cliente te paga directo. Buddy no cobra.")
                .buddyFont(12).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }

    private var emptyText: String {
        switch filter {
        case .pending:   return "No hay reservas por confirmar. Cuando un viajero pida una, saldrá aquí y en el chat."
        case .confirmed: return "Aún no hay reservas confirmadas."
        case .past:      return "Aquí verás las reservas que ya pasaron."
        }
    }

    private func departureCard(_ d: BookingDeparture) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(d.first.serviceName).buddyFont(17, .heavy).foregroundStyle(Color.verde900)
                    .fixedSize(horizontal: false, vertical: true)
                Text(BookingRules.when(d.first.date, d.first.time)
                     + (d.first.routeTo.map { " · a \($0)" } ?? ""))
                    .buddyFont(13).foregroundStyle(Color.inkMuted)
                if d.items.count > 1 {
                    Text("\(d.items.count) reservas · \(BookingRules.people(d.people))")
                        .buddyFont(13, .semibold).foregroundStyle(Color.verde900)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(d.items) { b in
                Divider()
                row(b)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
    }

    private func row(_ b: BizBooking) -> some View {
        let name = b.travelerName ?? "Viajero"
        return VStack(alignment: .leading, spacing: 12) {
            // Tocar a la persona abre su chat.
            Button { chat = BusinessChatTarget(conversationId: b.conversationId, title: name, asBusiness: true) } label: {
                HStack(spacing: 12) {
                    Text(String(name.prefix(1)).uppercased()).buddyFont(15, .bold).foregroundStyle(Color.verde900)
                        .frame(width: 40, height: 40).background(Color.paleSage, in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).buddyFont(15, .bold).foregroundStyle(Color.verde900)
                        Text(detail(b)).buddyFont(13).foregroundStyle(Color.inkMuted)
                            .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(BuddyFormat.priceShort(b.total)).buddyFont(16, .heavy).foregroundStyle(Color.verde900)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Abre el chat")
            if let note = b.note {
                Text("Nota: \(note)").buddyFont(13).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            if b.status == "pending" {
                BookingButtons(secondary: "Otro horario", primary: "Aceptar", working: working == b.id,
                               onSecondary: { proposing = b }, onPrimary: { Task { await accept(b) } })
                    .disabled(working != nil)
            } else if b.status == "proposed", let d = b.proposedDate, let t = b.proposedTime {
                HStack {
                    Text("Propusiste \(BookingRules.whenInline(d, t)). Falta que \(name) responda.")
                        .buddyFont(13, .semibold).foregroundStyle(Color(hex: "8A3F14"))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Cambiar") { proposing = b }
                        .buddyFont(13, .bold).foregroundStyle(Color.verde900).frame(minHeight: 44)
                }
                .padding(.horizontal, 12).padding(.vertical, 4)
                .background(Color(hex: "FBE7DA"), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func detail(_ b: BizBooking) -> String {
        var p = [BookingRules.people(b.people)]
        if let r = b.returnTime { p.append("regreso \(BookingRules.shortTime(r))") }
        switch filter {
        case .pending:   p.append(BuddyFormat.timeAgo(BuddyFormat.parseISO(b.createdAt)))
        case .confirmed: if let from = b.routeFrom { p.append("recoger en \(from)") }
        case .past:      p.append(b.statusText(asBusiness: true))
        }
        return p.joined(separator: " · ")
    }

    private func accept(_ b: BizBooking) async {
        working = b.id; errorText = nil
        defer { working = nil }
        do {
            store.replace(try await APIClient.shared.acceptBooking(b, asBusiness: true))
            Haptic.success()
        } catch {
            errorText = bookingErrorText(error)
            await store.load(farmId: farmId)   // quizá ya cambió: mostrar cómo está ahora
        }
    }
}

/// Los dos botones de una reserva, iguales en la pestaña y en el chat.
struct BookingButtons: View {
    let secondary: String
    let primary: String
    var working = false
    let onSecondary: () -> Void
    let onPrimary: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Button(action: onSecondary) {
                Text(secondary).buddyFont(14, .bold).foregroundStyle(Color.verde900)
                    .frame(maxWidth: .infinity).frame(minHeight: 44)
                    .overlay(Capsule().stroke(Color(hex: "DAD8CF"), lineWidth: 1)).contentShape(Capsule())
            }
            Button(action: onPrimary) {
                Group {
                    if working { ProgressView().tint(.white) } else { Text(primary).buddyFont(14, .bold).foregroundStyle(.white) }
                }
                .frame(maxWidth: .infinity).frame(minHeight: 44)
                .background(Color.verde900, in: Capsule())
            }
            .accessibilityLabel(primary)
        }
        .buttonStyle(.pressable)
    }
}

// MARK: – Elegir día (también en «Pedir reserva»)

struct DayStrip: View {
    let days: [Date]
    @Binding var selection: Int

    private static let short = es("EEE"), number = es("d"), long = es("EEEE d 'de' MMMM")
    private static func es(_ f: String) -> DateFormatter {
        let d = DateFormatter(); d.locale = Locale(identifier: "es_PE"); d.dateFormat = f; return d
    }
    /// Desde mañana: el mismo día suele ser tarde para confirmar.
    static func next14() -> [Date] { BookingRules.next14() }
    static func name(_ d: Date) -> String {
        let s = short.string(from: d).replacingOccurrences(of: ".", with: "")
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(days.enumerated()), id: \.element) { i, d in
                    let on = i == selection
                    Button { Haptic.select(); selection = i } label: {
                        VStack(spacing: 2) {
                            Text(Self.name(d)).buddyFont(12, .semibold)
                            Text(Self.number.string(from: d)).buddyFont(18, .heavy)
                        }
                        .foregroundStyle(on ? Color.white : Color.verde900)
                        .frame(width: 56).frame(minHeight: 64)
                        .background(on ? Color.verde900 : Color.white, in: RoundedRectangle(cornerRadius: 16))
                        .overlay { if !on { RoundedRectangle(cornerRadius: 16).stroke(Color(hex: "DAD8CF"), lineWidth: 1) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Self.long.string(from: d))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -20)
    }
}

// MARK: – «Otro horario» (pantalla completa, sin hojas)

struct ProposeTimeView: View {
    let booking: BizBooking
    let onDone: (BizBooking) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var days = DayStrip.next14()
    @State private var day = 0
    @State private var time: Date
    @State private var returnTime: Date
    @State private var sending = false
    @State private var errorText: String?

    init(booking: BizBooking, onDone: @escaping (BizBooking) -> Void) {
        self.booking = booking; self.onDone = onDone
        _time = State(initialValue: BookingRules.clock(booking.proposedTime ?? booking.time) ?? Date())
        _returnTime = State(initialValue: BookingRules.clock(booking.proposedReturnTime ?? booking.returnTime) ?? Date())
        let wanted = booking.proposedDate ?? booking.date
        _day = State(initialValue: DayStrip.next14().firstIndex { BookingRules.isoDay($0) == wanted } ?? 0)
    }

    private var same: Bool {
        BookingRules.isUnchanged(day: BookingRules.isoDay(days[day]), time: BookingRules.isoTime(time), booking: booking)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 14) {
                    CircleBackButton { dismiss() }
                    VStack(alignment: .leading, spacing: 2) {
                        ProductEyebrow(text: booking.serviceName)
                        Text("Otro horario").buddyFont(26, .heavy).tracking(-0.6).foregroundStyle(Color.verde900)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                Text("\(booking.travelerName ?? "El viajero") pidió \(BookingRules.whenInline(booking.date, booking.time)), para \(BookingRules.people(booking.people)).")
                    .buddyFont(15).foregroundStyle(Color.verde900).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Fecha").buddyFont(14, .heavy).foregroundStyle(Color.verde900).accessibilityAddTraits(.isHeader)
                    DayStrip(days: days, selection: $day)
                }
                timeRow("Hora", $time)
                if booking.returnTime != nil { timeRow("Hora de regreso", $returnTime) }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
        }
        .background(Color.lienzo.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if let errorText {
                    Text(errorText).buddyFont(13, .semibold).foregroundStyle(Color.errorRed)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(same ? (booking.proposedDate == nil ? "Es el mismo horario que pidió. Elige otro." : "Ya le propusiste este horario. Elige otro.") : "Le llega en el chat y tiene 24 h para responder.")
                    .buddyFont(12).foregroundStyle(Color.inkMuted).frame(maxWidth: .infinity, alignment: .leading)
                ProductBottomBarButton(title: sending ? "Enviando…" : "Proponer horario") { Task { await send() } }
                    .disabled(sending || same).opacity(sending || same ? 0.5 : 1)
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
            .background(Color.white.ignoresSafeArea(edges: .bottom))
        }
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .edgeSwipeBack { dismiss() }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func timeRow(_ title: String, _ value: Binding<Date>) -> some View {
        HStack {
            Text(title).buddyFont(14, .heavy).foregroundStyle(Color.verde900)
            Spacer()
            DatePicker(title, selection: value, displayedComponents: .hourAndMinute)
                .labelsHidden().tint(Color.verde900)
                .environment(\.locale, Locale(identifier: "es_PE_POSIX@hours=h23"))
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
    }

    private func send() async {
        sending = true; errorText = nil
        defer { sending = false }
        do {
            let b = try await APIClient.shared.proposeBooking(
                booking, date: BookingRules.isoDay(days[day]), time: BookingRules.isoTime(time),
                returnTime: booking.returnTime == nil ? nil : BookingRules.isoTime(returnTime))
            Haptic.success()
            onDone(b)
            dismiss()
        } catch { errorText = bookingErrorText(error) }
    }
}
