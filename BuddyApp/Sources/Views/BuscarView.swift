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
    /// Categoría desde la que se abrió (Listado). nil = toda la zona.
    var scope: String? = nil
    /// Todos los lugares, para abrir una categoría encima de Buscar.
    var allPlaces: [APIPlaceCard] = []
    /// Categoría abierta encima: al volver se sigue en Buscar, sin pasar por Inicio (13 Dic 2026).
    @State private var listado: ListadoRoute?
    /// Lugar abierto encima (desde una categoría abierta aquí).
    @State private var placeCard: APIPlaceCard?

    @Environment(\.dismiss) private var systemDismiss
    @Environment(\.slideDismiss) private var slideDismiss
    private func dismiss() { if let slideDismiss { slideDismiss() } else { systemDismiss() } }
    @State private var query = ""
    /// Buscar solo dentro de `scope` («En Fincas») o en todo Villa Rica.
    @State private var inScope = true
    private var activeScope: String? { inScope ? scope : nil }
    private func inCategory(_ c: APIPlaceCard) -> Bool { activeScope == nil || c.category == activeScope }
    @State private var recents = RecentSearches.load()
    @FocusState private var focused: Bool

    private static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es"))
    }
    private var words: [String] {
        Self.fold(query).split(separator: " ").map(String.init).filter { !$0.isEmpty }
    }
    /// Une la búsqueda con el lugar que se abre después. Es un id al azar, no el texto.
    @State private var searchId = UUID()

    /// Apunta la búsqueda cuando se deja de escribir: cuántas letras y cuántos resultados.
    private func countSearch() async {
        guard Telemetry.isOn, query.trimmingCharacters(in: .whitespaces).count >= 2 else { return }
        try? await Task.sleep(for: .milliseconds(900))
        guard !Task.isCancelled else { return }
        searchId = UUID()
        let f = found, places = f.tour.count + f.biz.count, n = query.count
        let total = f.cats.count + places + f.prods.count
        Telemetry.track(.searchDone(id: searchId, length: n, results: total, productHits: f.prods.count))
        if total == 0 { Telemetry.track(.searchNoResults(id: searchId, length: n)) }
    }

    private func matches(_ text: String) -> Bool {
        let f = Self.fold(text)
        return !words.isEmpty && words.allSatisfy { f.contains($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let scope { scopeChips(scope) }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if words.isEmpty { emptyState } else { results }
                }
                .padding(.horizontal, Spacing.edge)
                .padding(.top, 14)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .tracksScreen(.search)
        .background(Color.hueso.ignoresSafeArea())
        // El foco se pide al terminar la animación de entrada: pedido en onAppear,
        // iOS lo soltaba al acabar el empuje y lo primero que se escribía se perdía
        // (2 Dic 2026).
        .task {
            try? await Task.sleep(for: .milliseconds(250))
            focused = true
        }
        .background { Color.clear.slideCover(item: $placeCard) { PlaceCoverScreen(card: $0, source: .search, searchId: searchId) } }
        .task(id: query) { await countSearch() }
        .slideCover(item: $listado) { route in
            ListadoView(route: route, places: allPlaces,
                        onOpenPlace: { _ in },
                        // Su buscador vuelve a esta misma pantalla.
                        onOpenSearch: { _ in listado = nil },
                        // El lugar entra encima de la lista: nada se cierra antes.
                        opensOnTop: true, source: .search)
        }
    }

    // MARK: encabezado
    private var header: some View {
        HStack(spacing: 12) {
            CircleBackButton { dismiss() }
                .foregroundStyle(Color.tituloVerde)
                .background(Color.white, in: Circle())
                .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
            HStack(spacing: 10) {
                TextField(scope.map { "Buscar en \($0.lowercased())" } ?? "¿Qué quieres descubrir?", text: $query)
                    .focused($focused)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.verde900)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit { remember(query) }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        BuddyIcon(name: .cerrar, size: 14, color: .verde900, duotone: false)
                            .frame(width: 36, height: 36)
                            .background(Color.hueso, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Borrar búsqueda")
                } else {
                    BuddyIcon(name: .buscar, size: 18, color: .white, duotone: false)
                        .frame(width: 42, height: 42)
                        .background(Color.verde700, in: Circle())
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, 18).padding(.trailing, 5)
            .frame(height: 52)
            .background(Color.white, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.verde700, lineWidth: 2))
        }
        .padding(.horizontal, Spacing.edge)
        .padding(.top, 8).padding(.bottom, 6)
    }

    /// «En Fincas» / «En todo Villa Rica»: amplía la búsqueda sin salir.
    private func scopeChips(_ scope: String) -> some View {
        HStack(spacing: 8) {
            scopeChip(title: "En \(scope)", category: scope, on: inScope) { inScope = true }
            scopeChip(title: "En todo Villa Rica", category: nil, on: !inScope) { inScope = false }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.edge)
        .padding(.top, 6)
    }
    private func scopeChip(title: String, category: String?, on: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptic.select(); action() } label: {
            HStack(spacing: 6) {
                if let category {
                    CategoryGlyph(category: category, size: 14, color: on ? .white : .verde900,
                                  seedColor: on ? .terracota300 : .terracotta, duotone: false)
                }
                Text(title).font(.system(size: 12.5, weight: on ? .bold : .semibold))
            }
            .foregroundStyle(on ? Color.white : Color.verde900)
            .padding(.horizontal, 12).frame(height: 32)
            .background(on ? Color.verde700 : Color.white, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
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
                        subtitle: nil, fill: nil) { openCategory(c.name) }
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
    private var found: (cats: [(name: String, icon: BuddyIconName)], tour: [APIPlaceCard], biz: [APIPlaceCard], prods: [LocalProductTile]) {
        let cats = activeScope == nil ? categories.filter { matches($0.name) } : []
        let tour = touristPlaces.filter { inCategory($0) && (matches($0.name) || matches($0.category ?? "")) }
        let tourIds = Set(tour.map(\.id))
        let biz = businesses.filter { !tourIds.contains($0.id) && inCategory($0) && (matches($0.name) || matches($0.category ?? "")) }
        let prods = products.filter { inCategory($0.card) && (matches($0.product.name) || matches($0.card.name)) }
        return (cats, tour, biz, prods)
    }

    @ViewBuilder private var results: some View {
        let (cats, tour, biz, prods) = found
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
                        subtitle: "Categoría", fill: c.name) { openCategory(c.name) }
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
                    row(icon: AnyView(thumb(t.pres?.photos?.first?.url ?? t.product.coverUrl ?? t.card.coverUrl, fallback: .productos)), title: highlighted(t.product.name),
                        subtitle: productSubtitle(t), fill: t.product.name) { open { onOpenProduct(t) } }
                }
            }
        }
    }

    private func placeRow(_ card: APIPlaceCard) -> some View {
        // Los que entregan a domicilio no muestran distancia (su punto no es el del cliente).
        let dist = card.delivers == true ? "A domicilio" : HomePlaceCard.realDistance(card)?.replacingOccurrences(of: "A ", with: "")
        let sub = [card.category, dist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return row(icon: AnyView(thumb(card.coverUrl, fallback: .distancia)),
                   title: highlighted(readableBusinessName(card.name)), subtitle: sub.isEmpty ? nil : sub, fill: card.name,
                   category: card.category) {
            // Entra encima de Buscar; Atrás vuelve a los resultados (13 Dic 2026).
            if query.trimmingCharacters(in: .whitespaces).count >= 4 { remember(query) }
            focused = false
            presentSlide { placeCard = card }
        }
    }

    private func productSubtitle(_ t: LocalProductTile) -> String {
        let price = t.pres?.price ?? (t.product.presentations ?? []).filter { $0.visible != false }.compactMap(\.price).min()
        return [price.map { PlaceGuideDetailSheet.soles($0) }, t.pres?.label, "de \(readableBusinessName(t.card.name))"]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: piezas
    /// Foto del lugar o producto (como en el diseño); sin foto, el ícono.
    private func thumb(_ url: String?, fallback: BuddyIconName) -> some View {
        CachedImage(urlString: url) { img in img.resizable().scaledToFill() }
            placeholder: { BuddyIcon(name: fallback, size: 22, color: .verde900, duotone: false) }
            .frame(width: 48, height: 48)
            .background(Color.salvia50)
            .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func sectionTitle(_ t: String) -> some View {
        Text(t.uppercased())
            .font(.system(size: 11, weight: .heavy)).tracking(1.6)
            .foregroundStyle(Color.tituloVerde)
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle(title)
            content()
        }
    }

    /// Fila: ícono en cuadro salvia, título, subtítulo y la flecha que copia el texto al buscador.
    private func row(icon: AnyView, title: Text, subtitle: String?, fill: String?, category: String? = nil, action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Button(action: action) {
                HStack(spacing: 14) {
                    icon
                        .frame(width: 48, height: 48)
                        .background(Color.salvia50, in: RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 2) {
                        title.font(.system(size: 15.5)).foregroundStyle(Color.verde900).lineLimit(1)
                        if let subtitle {
                            HStack(spacing: 6) {
                                // El ícono de la categoría delante, como en las tarjetas.
                                if let category, !category.isEmpty {
                                    CategoryGlyph(category: category, size: 14, color: .inkMuted,
                                                  seedColor: .terracotta, duotone: false)
                                }
                                Text(subtitle).font(.system(size: 12)).foregroundStyle(Color.inkMuted).lineLimit(1)
                            }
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
            out[lo..<hi].font = .system(size: 15.5, weight: .heavy)
            out[lo..<hi].foregroundColor = Color.tituloVerde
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

    /// La lista de la categoría entra encima de Buscar (antes Buscar se cerraba,
    /// se veía Inicio y luego entraba la lista).
    private func openCategory(_ name: String) {
        if query.trimmingCharacters(in: .whitespaces).count >= 4 { remember(query) }
        guard !allPlaces.isEmpty else { open { onOpenCategory(name) }; return }
        focused = false
        presentSlide { listado = ListadoRoute(title: name, subtitle: "Lugares de Villa Rica", category: name) }
    }

    private func remember(_ text: String) {
        RecentSearches.add(text)
        recents = RecentSearches.load()
    }
}

