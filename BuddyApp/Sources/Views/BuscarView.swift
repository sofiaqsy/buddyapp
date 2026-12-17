import SwiftUI

// MARK: - Buscar (Keyla, 1 Dic 2026)
// Pantalla completa del tablero «Buscar · autocompletado» del rediseño. Se abre
// al tocar el buscador de Inicio. Busca sin tildes ni mayúsculas en lo que el
// Inicio ya cargó (funciona sin señal): categorías, lugares turísticos,
// negocios y productos locales.

/// Búsquedas recientes de este teléfono (comodidad local, no se sube a ningún lado).
enum RecentSearches {
    private static let key = "buddy.busquedasRecientes"
    static func load() -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func add(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 2 else { return }
        var list = load().filter { $0.compare(t, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame }
        list.insert(t, at: 0)
        UserDefaults.standard.set(Array(list.prefix(6)), forKey: key)
    }
}

struct BuscarView: View {
    let categories: [(name: String, icon: BuddyIconName)]
    let touristPlaces: [APIPlaceCard]
    let businesses: [APIPlaceCard]
    let products: [LocalProductTile]
    let onOpenCategory: (String) -> Void
    let onOpenPlace: (APIPlaceCard) -> Void
    let onOpenProduct: (LocalProductTile) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var recents = RecentSearches.load()
    @FocusState private var focused: Bool

    private static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es"))
    }
    private var words: [String] {
        Self.fold(query).split(separator: " ").map(String.init).filter { !$0.isEmpty }
    }
    private func matches(_ text: String) -> Bool {
        let f = Self.fold(text)
        return !words.isEmpty && words.allSatisfy { f.contains($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if words.isEmpty { emptyState } else { results }
                }
                .padding(.horizontal, Spacing.edge)
                .padding(.top, 20)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.white, in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
            .background(alignment: .bottom) { Color.white.frame(height: 60).offset(y: 40).ignoresSafeArea() }
        }
        .tracksScreen(.search)
        .background(Color.hueso.ignoresSafeArea())
        // El foco se pide al terminar la animación de entrada: pedido en onAppear,
        // iOS lo soltaba al acabar el empuje y lo primero que se escribía se perdía
        // (2 Dic 2026).
        .task {
            try? await Task.sleep(for: .milliseconds(450))
            focused = true
        }
    }

    // MARK: encabezado
    private var header: some View {
        HStack(spacing: 10) {
            Button { Haptic.light(); dismiss() } label: {
                BuddyIcon(name: .atras, size: 22, duotone: false)
                    .frame(width: 44, height: 44)
                    .backHitArea()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Volver")
            HStack(spacing: 8) {
                TextField("¿Qué quieres descubrir?", text: $query)
                    .focused($focused)
                    .font(.system(size: 16))
                    .foregroundStyle(Color.verde900)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit { remember(query) }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        BuddyIcon(name: .cerrar, size: 14, color: .verde900, duotone: false)
                            .frame(width: 28, height: 28)
                            .background(Color.salvia50, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Borrar búsqueda")
                }
                BuddyIcon(name: .buscar, size: 18, color: .white, duotone: false)
                    .frame(width: 36, height: 36)
                    .background(Color.verde900, in: Circle())
                    .accessibilityHidden(true)
            }
            .padding(.leading, 18).padding(.trailing, 4)
            .frame(height: 46)
            .background(Color.white, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.verde900, lineWidth: 1.5))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
    }

    // MARK: sin texto: recientes y categorías
    @ViewBuilder private var emptyState: some View {
        if !recents.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("Búsquedas recientes")
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(recents, id: \.self) { r in
                            Button { query = r } label: {
                                HStack(spacing: 6) {
                                    BuddyIcon(name: .horario, size: 13, color: .inkMuted, duotone: false)
                                    Text(r).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.verde900)
                                }
                                .padding(.horizontal, 12).frame(height: 34)
                                .overlay(Capsule().strokeBorder(Color.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        if !categories.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                sectionTitle("Explora por categoría")
                // Solo tres categorías (Keyla, 1 Dic 2026); debajo, sugerencias de cada grupo.
                ForEach(categories.prefix(3), id: \.name) { c in
                    row(icon: AnyView(BuddyIcon(name: c.icon, size: 22)), title: Text(c.name).fontWeight(.semibold),
                        subtitle: nil, fill: nil) { open { onOpenCategory(c.name) } }
                }
            }
        }
        if !touristPlaces.isEmpty {
            group("Lugares turísticos") { ForEach(touristPlaces.prefix(3)) { card in placeRow(card) } }
        }
        let tourIds = Set(touristPlaces.map(\.id))
        let biz = businesses.filter { !tourIds.contains($0.id) }
        if !biz.isEmpty {
            group("Negocios") { ForEach(biz.prefix(3)) { card in placeRow(card) } }
        }
        if !products.isEmpty {
            group("Productos locales") {
                ForEach(products.prefix(3)) { t in
                    row(icon: AnyView(BuddyIcon(name: .productos, size: 22)), title: Text(t.product.name),
                        subtitle: productSubtitle(t), fill: t.product.name) { open { onOpenProduct(t) } }
                }
            }
        }
    }

    // MARK: con texto: resultados agrupados
    @ViewBuilder private var results: some View {
        let cats = categories.filter { matches($0.name) }
        let tour = touristPlaces.filter { matches($0.name) || matches($0.category ?? "") }
        let tourIds = Set(tour.map(\.id))
        let biz = businesses.filter { !tourIds.contains($0.id) && (matches($0.name) || matches($0.category ?? "")) }
        let prods = products.filter { matches($0.product.name) || matches($0.card.name) }
        if cats.isEmpty && tour.isEmpty && biz.isEmpty && prods.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sin resultados para «\(query)»").font(BT.headline).foregroundStyle(Color.verde900)
                Text("Busca lugares, negocios y productos. Prueba con otra palabra, como café o miel.")
                    .font(BT.footnote).foregroundStyle(Color.inkMuted)
            }
        }
        if !cats.isEmpty {
            group("Categorías") {
                ForEach(cats.prefix(3), id: \.name) { c in
                    row(icon: AnyView(BuddyIcon(name: c.icon, size: 22)), title: highlighted(c.name),
                        subtitle: "Categoría", fill: c.name) { open { onOpenCategory(c.name) } }
                }
            }
        }
        if !tour.isEmpty {
            group("Lugares turísticos") {
                ForEach(tour.prefix(5)) { card in placeRow(card) }
            }
        }
        if !biz.isEmpty {
            group("Negocios") {
                ForEach(biz.prefix(6)) { card in placeRow(card) }
            }
        }
        if !prods.isEmpty {
            group("Productos locales") {
                ForEach(prods.prefix(6)) { t in
                    row(icon: AnyView(BuddyIcon(name: .productos, size: 22)), title: highlighted(t.product.name),
                        subtitle: productSubtitle(t), fill: t.product.name) { open { onOpenProduct(t) } }
                }
            }
        }
    }

    private func placeRow(_ card: APIPlaceCard) -> some View {
        // Los que entregan a domicilio no muestran distancia (su punto no es el del cliente).
        let dist = card.delivers == true ? "A domicilio" : HomePlaceCard.realDistance(card)?.replacingOccurrences(of: "A ", with: "")
        let sub = [card.category, dist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return row(icon: AnyView(BuddyIcon(name: .distancia, size: 22, color: .verde900, duotone: false)),
                   title: highlighted(readableBusinessName(card.name)), subtitle: sub.isEmpty ? nil : sub, fill: card.name) {
            open { onOpenPlace(card) }
        }
    }

    private func productSubtitle(_ t: LocalProductTile) -> String {
        let price = t.pres?.price ?? (t.product.presentations ?? []).filter { $0.visible != false }.compactMap(\.price).min()
        return [price.map { PlaceGuideDetailSheet.soles($0) }, t.pres?.label, "de \(readableBusinessName(t.card.name))"]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: piezas
    private func sectionTitle(_ t: String) -> some View {
        Text(t.uppercased())
            .font(.system(size: 11, weight: .bold)).tracking(1)
            .foregroundStyle(Color.inkMuted)
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle(title)
            content()
        }
    }

    /// Fila: ícono en cuadro salvia, título, subtítulo y la flecha que copia el texto al buscador.
    private func row(icon: AnyView, title: Text, subtitle: String?, fill: String?, action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Button(action: action) {
                HStack(spacing: 14) {
                    icon
                        .frame(width: 40, height: 40)
                        .background(Color.salvia50, in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 2) {
                        title.font(.system(size: 15)).foregroundStyle(Color.verde900).lineLimit(1)
                        if let subtitle {
                            Text(subtitle).font(.system(size: 12)).foregroundStyle(Color.inkMuted).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let fill {
                Button { query = fill } label: {
                    Image(systemName: "arrow.up.left")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.inkMuted)
                        .frame(width: 36, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Usar «\(fill)» en la búsqueda")
            }
        }
        .padding(.vertical, 4)
    }

    /// El texto con las letras buscadas en negrita (sin importar tildes ni mayúsculas).
    private func highlighted(_ text: String) -> Text {
        let folded = Self.fold(text) as NSString
        var bold = IndexSet()
        for w in words {
            let r = folded.range(of: w)
            if r.location != NSNotFound, r.location + r.length <= (text as NSString).length {
                bold.insert(integersIn: r.location..<(r.location + r.length))
            }
        }
        var out = AttributedString(text)
        let ns = text as NSString
        for range in bold.rangeView {
            let sub = ns.substring(with: NSRange(location: range.lowerBound, length: range.count))
            let prefix = ns.substring(to: range.lowerBound)
            let lo = out.characters.index(out.startIndex, offsetBy: prefix.count)
            guard let hi = out.characters.index(lo, offsetBy: sub.count, limitedBy: out.endIndex) else { continue }
            out[lo..<hi].font = .system(size: 15, weight: .bold)
        }
        return Text(out)
    }

    /// Guarda la búsqueda, cierra esta pantalla y luego abre lo elegido.
    private func open(_ go: @escaping () -> Void) {
        // Se guarda el texto completo escrito (no medio nombre) solo si tiene sentido;
        // los recientes vienen sobre todo de buscar con el botón del teclado.
        if query.trimmingCharacters(in: .whitespaces).count >= 4 { remember(query) }
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { go() }
    }

    private func remember(_ text: String) {
        RecentSearches.add(text)
        recents = RecentSearches.load()
    }
}

