import SwiftUI
import AVFoundation
import MapKit
import PhotosUI
import os

// MARK: – CATEGORY PICKER

// Reutilizable: el mismo composer del modal se embebe en la Home para iniciar
// el flujo de ayuda sin pasos intermedios.
/// Mientras se pellizca una foto, nada más se mueve: ni el carrusel ni el
/// Home. Con el scroll vivo, el menor desplazamiento del dedo arrastraba la
/// pantalla y el zoom se perdía a mitad del gesto.
final class CarouselZoomState: ObservableObject {
    static let shared = CarouselZoomState()
    @Published var isZooming = false
    private init() {}
}

struct CategoryPickerView: View {
    /// El más cercano con margen lo calcula SpotsStore; aquí solo se lee.
    @ObservedObject private var spotsStore = SpotsStore.shared
    @ObservedObject private var zoomState = CarouselZoomState.shared
    var buddyCount: Int = 0
    var preselectedCategory: String? = nil
    var destinationName: String? = nil
    var onDestinationTap: (() -> Void)? = nil
    var activeBuddyName: String? = nil
    var activeBuddyAvatarUrl: String? = nil
    var communityContext: APIPlaceContext? = nil
    /// Fotos reales de lugares del destino — cuando hay datos, reemplazan la
    /// grilla de categorías por el carrusel "Explora {ciudad}". El botón
    /// "Consultar sobre este lugar" todavía no dispara ninguna acción.
    var placeCards: [APIPlaceCard] = []
    /// Ubicación para el descubrimiento con Google (GET /feed/discover). nil = no
    /// se pide. La petición sale DESPUÉS de pintar el Inicio y nunca lo bloquea.
    var discoverLat: Double? = nil
    var discoverLng: Double? = nil
    /// True while InicioView is still loading data. Renders this exact component
    /// redacted instead of a hand-built skeleton, so there is zero visual jump when
    /// real data arrives — same layout, padding, radius, just real content
    /// fading in where the placeholder bars were. The heading stays un-redacted: it's
    /// static copy, not data, so it can (and should) be visible from frame one.
    var isSkeleton: Bool = false
    /// Cuando true, el modo pioneer NO auto-habilita el botón — se exige selección de categoría.
    /// Pasar true desde noTripComposer cuando no hay buddies en la zona.
    var pioneerRequiresCategory: Bool = false
    /// La grilla de categorías dejó de ser un componente de Home: ahí las
    /// intenciones ya no se eligen, se eligen dentro de la conversación. Con
    /// esto en true la Home muestra las fotos de la comunidad y, si todavía no
    /// hay fotos para este lugar, solo el CTA — nunca la grilla.
    var hidesCategoryGrid: Bool = false
    /// Último mensaje del hilo con el buddy asignado, para que el CTA cuente
    /// en qué quedó la conversación y no solo con quién es.
    var activeBuddySubtitle: String? = nil
    var activeBuddyHasUnread: Bool = false
    /// Categoría de una solicitud propia todavía sin atender. Con esto el CTA
    /// dice que la búsqueda sigue viva en vez de invitar a empezar otra.
    var searchingCategoryKey: String? = nil
    /// Abre el hilo con el buddy asignado. Sin esto el CTA seguiría llevando a
    /// iniciar una conversación que ya existe.
    var onOpenBuddyChat: (() -> Void)? = nil
    /// Tocar la card ya centrada abre ese lugar en el mapa. Nil donde no hay a
    /// dónde navegar —dentro de la conversación, por ejemplo—, y ahí el tap
    /// sobre la del medio simplemente no hace nada, como antes.
    var onOpenPlace: ((APIPlaceCard) -> Void)? = nil
    var isLoading: Bool = false
    /// El CTA del carrusel ya no dispara una búsqueda: abre la conversación.
    /// Ese cambio de verbo es todo el rediseño — la ayuda deja de ser una
    /// pantalla que se completa y pasa a ser un hilo que se inicia.
    /// Va ANTES de onRequest para que este último siga siendo el parámetro
    /// final y los call sites conserven la trailing closure.
    var onStartConversation: (() -> Void)? = nil
    /// Sube cada vez que el usuario vuelve a tocar el tab Inicio: es la señal
    /// de "muéstrame otra cosa". Rehace el orden y salta a la primera
    /// recomendación de la tanda nueva.
    var reshuffleToken: Int = 0
    let onRequest: (String, String?) async -> Void

    @State private var selected: BuddyCategory? = nil
    /// scrollPosition(id:) actualiza esto EN VIVO mientras el dedo arrastra
    /// (documentado por Apple: "updates this binding as the scroll position
    /// changes"). Fuente de verdad única para CTA/dots/zIndex — congelarlo
    /// hasta el touch-up (como se hizo antes) no evitaba ningún error de
    /// índice, solo dejaba el z-order desactualizado durante todo el drag.
    /// Para el ajuste de `paso` a la grilla física de píxeles — puntos y
    /// píxeles no son la misma unidad, y multiplicar/dividir por esto es lo
    /// correcto en vez de redondear puntos a secas.
    @Environment(\.displayScale) private var feedDisplayScale
    @State private var carouselCenterId: String? = nil
    /// Índice LÓGICO de la recomendación activa. Puede crecer o bajar sin
    /// límite: la foto sale del módulo (feedFoto), así que no hay principio
    /// ni final ni ventana de páginas que se pueda agotar.
    @State private var feedPosicion: Int = 0
    /// Posición de asentado: SOLO la mueve `withAnimation` (el resorte al
    /// soltar) o una asignación directa puntual en los tres bordes de
    /// transición (cancelar un resorte en curso, migrar el remanente antes
    /// de animar, resetear al terminar). Nunca se escribe frame a frame.
    /// Mezclar escritura animada y escritura directa por-frame en la MISMA
    /// propiedad es justo lo que generaba los `Invalid sample
    /// AnimatablePair`: SwiftUI llevaba una curva de interpolación para
    /// esta `.offset` y cada frame de arrastre la reiniciaba a mitad de
    /// camino. Separar en dos propiedades — una que SOLO anima, otra que
    /// SOLO se escribe por-frame — es lo que elimina el conflicto de raíz.
    @State private var feedBaseOffset: CGFloat = 0
    /// Espejo del valor REALMENTE dibujado de `feedBaseOffset`, cuadro a
    /// cuadro, incluso a mitad de un resorte. Leer `feedBaseOffset`
    /// directamente durante una animación en curso da el DESTINO (SwiftUI
    /// actualiza el `@State` al instante; solo el DIBUJO interpola), no el
    /// punto intermedio en pantalla — por eso un gesto que interrumpía un
    /// asentado en pleno vuelo heredaba de golpe el valor final y saltaba.
    /// `FeedOffsetTracker` usa `animatableData` (que SÍ recibe el valor
    /// interpolado cuadro a cuadro desde Core Animation) para mantener esta
    /// caja al día con lo que el usuario ve de verdad. Es una clase, no
    /// `@State`: escribirla desde `animatableData` ocurre en medio de un
    /// ciclo de render, y mutar `@State` ahí dispara "Modifying state during
    /// view update".
    private final class FeedOffsetBox {
        var value: CGFloat = 0
    }
    @State private var feedOffsetBox = FeedOffsetBox()
    /// Traducción del dedo: SOLO se escribe por asignación directa, cada
    /// frame de `.onChanged`, 1:1 con el gesto. NUNCA pasa por
    /// `withAnimation`. La posición visual final es `feedBaseOffset +
    /// feedDragTranslation` — la suma, no una propiedad compartida.
    @State private var feedDragTranslation: CGFloat = 0
    /// Punto de partida de ESTE gesto dentro de `feedDragTranslation`,
    /// fijado en el primer onChanged que se atiende. Sin esto, un segundo
    /// swipe que empieza mientras el primero todavía se está asentando
    /// saltaría de golpe. Con el ancla, el segundo gesto continúa desde la
    /// posición visual actual (ver "cancela el resorte" más abajo), la
    /// interrumpe al instante y no hay salto ni espera.
    @State private var feedDragAnchor: CGFloat? = nil
    /// true mientras la tarjeta que ganó el gesto anterior todavía está
    /// animando hacia su sitio. Solo gatea las acciones de accesibilidad
    /// (feedSalto) — el gesto de arrastre NUNCA se bloquea por esto, para
    /// que el siguiente swipe pueda interrumpir de inmediato.
    @State private var feedAnimando = false
    /// Generación del gesto actual. Se incrementa cada vez que arranca un
    /// gesto FÍSICO nuevo (primer onChanged de ese toque). El `completion`
    /// de `withAnimation` para un asentado NO se cancela solo porque
    /// cancelemos feedBaseOffset sin animar en el gesto nuevo — sigue
    /// programado con `.logicallyComplete` y dispara igual, más tarde, con
    /// o sin gesto nuevo encima. Sin esta ficha, ese completion tardío pisa
    /// feedPosicion/feedBaseOffset con los del asentado VIEJO mientras el
    /// segundo swipe ya está en curso — el salto/hueco que se veía. El
    /// completion se compara contra esto antes de escribir nada; si ya no
    /// coincide, es de un gesto superado y no debe tocar el estado.
    @State private var feedGestureToken = 0
    /// Solo para el diagnóstico [FEED INTERRUPT]: el `targetOffset` del
    /// asentado en curso, para poder loguearlo cuando un gesto nuevo lo
    /// interrumpe.
    @State private var feedTargetOffset: CGFloat = 0
    @State private var feedSecuencia: [ExplorePhoto] = []
    /// Lugar cuyas fotos de Google se están viendo. Vive aquí y no en la tarjeta:
    /// las tarjetas se recrean al paginar y la hoja se cerraría sola.
    @State private var googleHoja: GoogleHoja?
    /// Lugares descubiertos con Google. SOLO en memoria: no entran a SpotsStore (que
    /// persiste a disco), ni a ImageCache, ni a ningún archivo.
    @State private var descubrimiento: [APIDiscoverItem] = []
    /// true tras un 404: función apagada o usuario fuera de la lista de testers.
    /// Se deja de preguntar mientras dure la sesión de la app.
    @State private var descubrimientoApagado = false
    @State private var descubrimientoUltima: (lat: Double, lng: Double, fecha: Date)?
    /// Cuánto hay que correr la página para leer la secuencia. Lo mueve solo
    /// reconstruirFeed, para que la tarjeta visible siga siendo la misma
    /// cuando el orden cambia debajo.
    @State private var feedDesfase: Int = 0
    /// Solo para el log de tiempos: la primera vez que hay una recomendación
    /// asentada en pantalla.
    @State private var feedPrimeraMedida = false

    struct BuddyCategory: Identifiable {
        let id = UUID()
        let icon: String; let label: String; let apiKey: String
    }

    private let categories: [BuddyCategory] = [
        .init(icon: "car.fill",       label: "Transporte",     apiKey: "transport"),
        .init(icon: "cup.and.saucer", label: "Comer",          apiKey: "food"),
        .init(icon: "bag.fill",       label: "Compras",        apiKey: "shopping"),
        .init(icon: "figure.hiking",  label: "Actividades",    apiKey: "activities"),
        .init(icon: "bed.double",     label: "Alojamiento",    apiKey: "accommodation"),
        .init(icon: "lightbulb.fill", label: "Consejos",apiKey: "recommendations"),
    ]

    private let subtitles: [String: String] = [
        "transport":     "Rutas y movilidad",
        "food":          "Restaurantes y sabores locales",
        "shopping":      "Productos locales",
        "translation":   "Frases, señales y más",
        "activities":    "Tours y experiencias",
        "accommodation": "Hoteles y hospedajes",
        "emergency":     "Emergencias y consejos útiles",
        "recommendations": "Recomendaciones",
    ]

    // En estado pioneer (sin buddies registrados en el lugar), el botón siempre
    // está habilitado aunque no haya categoría seleccionada: la intención es
    // "necesito ayuda", el sistema resuelve el flujo internamente.
    private var canRequest: Bool {
        selected != nil || activeBuddyName != nil
            || (!pioneerRequiresCategory && communityContext != nil && communityContext!.totalBuddies == 0)
    }

    /// El carrusel ocupa el hueco donde antes iba la grilla de 6 categorías,
    /// pero NO es un selector: las fotos inspiran, no se eligen. Por eso el
    /// subtítulo y la línea de disponibilidad cambian de forma y de lugar
    /// según qué se esté mostrando.
    /// El esqueleto cuenta como carrusel: sin esto la línea de disponibilidad
    /// se dibujaba ARRIBA (su lugar cuando no hay fotos) y empujaba las cards
    /// unos 20pt hacia abajo, así que al cargar todo el bloque saltaba. Es la
    /// misma razón por la que el subtítulo también tiene que ser el de explorar
    /// desde el primer frame: lo que se promete y lo que llega deben ocupar el
    /// mismo espacio.
    private var showsExploreCarousel: Bool {
        !placeCards.isEmpty || !descubrimiento.isEmpty || (isSkeleton && hidesCategoryGrid)
    }

    private var subtitleAttributed: AttributedString {
        guard !showsExploreCarousel else { return exploreSubtitleAttributed }
        if let city = destinationName {
            var prefix = AttributedString("Elige el tema de tu consulta. Te conectaremos con una persona que conozca ")
            prefix.foregroundColor = UIColor(Color.inkMuted)

            var cityStr = AttributedString(city)
            cityStr.foregroundColor = UIColor(Color.brand)
            cityStr.inlinePresentationIntent = .stronglyEmphasized
            if onDestinationTap != nil {
                cityStr.underlineStyle = .single
                cityStr.link = URL(string: "buddy://destination")
            }

            var dot = AttributedString(".")
            dot.foregroundColor = UIColor(Color.inkMuted)

            return prefix + cityStr + dot
        } else {
            var str = AttributedString("Elige el tema de tu consulta. Te conectaremos con una persona que conozca el lugar.")
            str.foregroundColor = UIColor(Color.inkMuted)
            return str
        }
    }

    /// Describe lo que el usuario está viendo, sin pedirle que elija nada. El
    /// subtítulo viejo ("Elige el tema de tu consulta") venía del flujo de 6
    /// categorías: al quedar sobre el carrusel, mandaba a elegir y lo único
    /// elegible a la vista eran las fotos.
    private var exploreSubtitleAttributed: AttributedString {
        // Sin la ciudad: ahora la dice el botón ("Consultar en Breña"), que es
        // donde el destino importa —es lo que va a pasar al tocarlo— y no como
        // una coletilla del subtítulo.
        var str = AttributedString("Recomendado por buddies.")
        str.foregroundColor = UIColor(Color.inkMuted)
        return str
    }

    /// La bisagra entre las fotos y el CTA: nombra la ciudad y la disponibilidad
    /// en la misma frase, para encadenar lugar → persona → consulta. Va DEBAJO
    /// del carrusel, no arriba: ahí deja de ser una estadística suelta y pasa a
    /// explicar qué son esas fotos y por qué llevan al botón.
    private var exploreAvailabilityText: String {
        // "Ayudan en esta zona" y no "cerca de ti": el conteo es por COBERTURA
        // del punto, y la distancia que la respalda es a la zona del buddy, no
        // al buddy. Afirmar cercanía sería inventar un dato.
        let n = communityContext?.buddies ?? buddyCount
        guard n > 0 else { return "Aún no hay buddies en esta zona" }
        return n == 1
            ? "1 buddy conoce esta zona"
            : "\(n) buddies conocen esta zona"
    }

    private var noBuddies: Bool {
        guard activeBuddyName == nil else { return false }
        if let ctx = communityContext { return ctx.buddies <= 0 && ctx.totalBuddies <= 0 }
        return buddyCount <= 0
    }

    /// Texto debajo del botón "Hablar con un buddy".
    /// Refleja el estado de la comunidad en lugar de hablar de errores del sistema.
    private var availabilityText: String {
        // Si hay un buddy activo asignado, siempre el mensaje de continuidad
        if activeBuddyName != nil { return "Tu buddy sigue disponible para ayudarte." }

        guard let ctx = communityContext else {
            // Sin contexto (ContactarBuddyView con journey activo): fallback numérico
            if buddyCount <= 0 { return "Te conectamos con el primer buddy disponible" }
            return buddyCount == 1
                ? "1 buddy disponible para ti ahora"
                : "\(buddyCount) buddies disponibles para ti ahora"
        }

        if ctx.buddies > 0 {
            return ctx.buddies == 1
                ? "1 buddy disponible para ti ahora"
                : "\(ctx.buddies) buddies disponibles para ti ahora"
        }
        if ctx.totalBuddies > 0 {
            return ctx.totalBuddies == 1
                ? "1 buddy ayuda en esta zona. Ahora mismo está ocupado."
                : "\(ctx.totalBuddies) buddies ayudan en esta zona. Ahora mismo están ocupados."
        }
        if ctx.stories > 0 {
            return ctx.stories == 1
                ? "1 viajero ya visitó aquí. Aún buscamos buddies locales."
                : "\(ctx.stories) viajeros visitaron aquí. Aún buscamos buddies locales."
        }
        return "Todavía no hay buddies aquí. Sé el primero en explorar."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Hero heading
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    Text("Consulta con un ").foregroundColor(Color.ink)
                    + Text("buddy").foregroundColor(Color.brand)
                }
                .font(BT.displayLarge)
                .lineLimit(isSkeleton ? 1 : nil)
                .minimumScaleFactor(isSkeleton ? 0.8 : 1)
                Text(subtitleAttributed)
                    .font(BT.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.openURL, OpenURLAction { url in
                        if url.absoluteString == "buddy://destination" {
                            onDestinationTap?()
                            return .handled
                        }
                        return .systemAction(url)
                    })
                    .redacted(reason: isSkeleton ? .placeholder : [])

                // Disponibilidad de la comunidad — junto al contexto del lugar,
                // antes de que el usuario elija su necesidad. Con carrusel se
                // muestra DEBAJO de las fotos (ver exploreAvailabilityText), no
                // acá: ahí hace de puente entre lo que se ve y el botón.
                if activeBuddyName == nil && !showsExploreCarousel {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(noBuddies ? Color.sand : Color.onlineGreen)
                            .frame(width: 6, height: 6)
                        Text(availabilityText)
                            .font(BT.caption1)
                            .foregroundStyle(Color.inkMuted)
                    }
                    .padding(.top, 2)
                    .redacted(reason: isSkeleton ? .placeholder : [])
                }
            }
            .padding(.horizontal, Spacing.edge)
            // Con el carrusel (la Home) el logo de la barra queda justo encima:
            // los 16 de siempre sumados al aire propio de la barra abrían un
            // hueco que separaba el logo del título en vez de agruparlos. En el
            // resto de pantallas el bloque sigue con su respiro habitual.
            .padding(.top, showsExploreCarousel ? Spacing.xs : Spacing.md)
            .padding(.bottom, Spacing.lg / 2)
            .layoutPriority(1)

            if isSkeleton && hidesCategoryGrid {
                // El esqueleto imita el carrusel y no el CTA suelto: mientras
                // cargaba, la Home prometía un botón y entregaba fotos, así que
                // el layout saltaba entero al llegar los datos. Con las mismas
                // medidas y la misma card central agrandada, lo que aparece
                // después ocupa exactamente el lugar que ya estaba reservado.
                exploreSkeleton
                    .padding(.top, exploreTopOffset)
            } else if !placeCards.isEmpty || !descubrimiento.isEmpty {
                // Más abajo que el título: el carrusel queda en la zona del
                // pulgar y deslizar las cards no obliga a estirar la mano.
                exploreCarousel
                    .padding(.top, exploreTopOffset)
            } else if hidesCategoryGrid {
                consultCTA
                    .padding(.horizontal, Spacing.edge)
                    .redacted(reason: isSkeleton ? .placeholder : [])
                    .disabled(isSkeleton)
            } else {
            // 2×3 grid — icon circle + title + subtitle
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach(categories) { cat in
                    let isSelected = selected?.id == cat.id
                    let subtitle   = subtitles[cat.apiKey] ?? ""
                    Button {
                        // Tocar la necesidad DISPARA la búsqueda de inmediato —
                        // sin paso intermedio de confirmar en el CTA. La celda
                        // queda marcada como feedback visual mientras arranca.
                        guard !isLoading, !isSkeleton else { return }
                        withAnimation(.easeInOut(duration: 0.2)) { selected = cat }
                        Haptic.medium()
                        let key = cat.apiKey
                        Task {
                            await onRequest(key, nil)
                            await MainActor.run { selected = nil }
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(isSelected ? Color.brand.opacity(0.12) : Color.groupedBg)
                                    .frame(width: 40, height: 40)
                                Image(systemName: cat.icon)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(isSelected ? Color.brand : Color.accent)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(cat.label)
                                    .font(BT.footnoteBold)
                                    .foregroundStyle(isSelected ? Color.brand : Color.ink)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                Text(subtitle)
                                    .font(BT.caption1)
                                    .foregroundStyle(Color.inkMuted)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.surface)
                        .clipShape(RoundedRectangle(cornerRadius: Radius.md))
                        .overlay(RoundedRectangle(cornerRadius: Radius.md)
                            .stroke(isSelected ? Color.brand.opacity(0.4) : Color.border, lineWidth: isSelected ? 1.5 : 1))
                    }
                    .buttonStyle(.pressable)
                }
            }
            .redacted(reason: isSkeleton ? .placeholder : [])
            .disabled(isSkeleton)
            .padding(.horizontal, Spacing.edge)
            }

            // Solo fuera del carrusel del Home: ahí este aire fijo le
            // robaba alto a la foto (que ya lo reparte sola con maxHeight
            // infinito) y dejaba una franja muerta debajo del botón, pegada
            // a la tab bar — la foto y el botón quedaban más arriba de lo
            // que debían, lejos del pulgar.
            if !showsExploreCarousel {
                Spacer().frame(height: Spacing.md)
            }
        }
        .onAppear {
            if let key = preselectedCategory, selected == nil {
                selected = categories.first { $0.apiKey == key }
            }
        }
        .onDisappear {
            // La selección de categoría no debe persistir entre visitas al tab.
            // Si hay un buddy activo, el botón se habilita vía activeBuddyName, no vía selected.
            selected = nil
        }
    }

    /// Dice la CIUDAD del contexto, no la de la card centrada: la consulta es
    /// sobre el destino completo. Atarlo a la foto del medio haría que el texto
    /// cambiara al deslizar, y eso le enseñaría al usuario que las fotos SÍ son
    /// un selector — justo lo contrario de lo que el carrusel comunica.
    private var consultCTA: some View {
        Button {
            Haptic.medium()
            if activeBuddyName != nil { onOpenBuddyChat?() } else { onStartConversation?() }
        } label: {
            // El ícono comparte fila SOLO con el título (misma altura de
            // referencia para centrarse), y el subtítulo va como renglón
            // aparte, indentado para calzar bajo el título. Antes los tres
            // (ícono, título, subtítulo) vivían en el mismo HStack y el
            // ícono se centraba contra el BLOQUE de dos líneas, así que
            // quedaba más abajo que el título en vez de a su altura.
            //
            // El ZStack de abajo resuelve un problema aparte: la línea del
            // subtítulo reserva su alto SIEMPRE (con o sin texto), para que
            // el botón no cambie de tamaño al pasar a "Buscando…". Pero esa
            // reserva vivía COMO fila, debajo de la visible, así que sin
            // subtítulo el título quedaba pegado arriba y todo ese aire
            // reservado caía abajo, nunca repartido. Un sizer invisible fija
            // el alto total (el mismo de siempre) y el contenido visible se
            // centra DENTRO de ese alto — con subtítulo, ya lo llena entero
            // y no se mueve; sin él, la fila de arriba queda al medio.
            // El sizer define el alto (fijo, intrínseco, SIN maxHeight
            // infinito: eso volvía al botón "codicioso" de todo el alto
            // disponible y dejaba la foto de arriba en 0). El contenido
            // visible va de overlay encima, sin afectar el tamaño del
            // botón — solo se reposiciona dentro de él.
            // maxWidth infinito es seguro acá (lo acota el ancho fijo de la
            // fila, nunca el alto): es lo mismo que ya hacía el Spacer real
            // para llegar al borde. minHeight/maxHeight iguales (34, sin
            // infinito) es lo que evita la fila codiciosa de antes.
            VStack(alignment: .leading, spacing: 2) {
                Color.clear.frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34)
                Text(ctaSubtitle ?? " ")
                    .font(BT.caption1)
                    .lineLimit(1)
            }
            .opacity(0)
            .accessibilityHidden(true)
            .overlay(alignment: .leading) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 10) {
                        ctaLeading
                        ctaTitleText
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        ctaTrailing
                    }
                    if let sub = ctaSubtitle {
                        Text(sub)
                            .font(BT.caption1)
                            .foregroundStyle(Color.inkMuted)
                            .lineLimit(1)
                            .padding(.leading, 44) // 34 del ícono + 10 de espacio
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.sm))
            .overlay(RoundedRectangle(cornerRadius: Radius.sm).strokeBorder(Color.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    /// Un solo control para los tres momentos: nadie todavía, buscando, y buddy
    /// asignado. Comparten forma a propósito — el botón se va llenando a medida
    /// que avanza la historia en vez de ser reemplazado por otra cosa.
    private var ctaTitleText: Text {
        // Con buddy el nombre solo no decía qué es esa persona ni por qué está
        // ahí. La etiqueta va en peso normal y el nombre en bold: lo que se lee
        // primero sigue siendo quién.
        if let name = activeBuddyName {
            return Text("Tu buddy asignado: ")
                .font(BT.footnote)
                .foregroundColor(Color.inkMuted)
                + Text(name)
                .font(BT.footnoteBold)
                .foregroundColor(Color.ink)
        }
        // El botón nombra el DESTINO: dice a dónde va la consulta, que es lo
        // que el subtítulo dejó de repetir. Sin destino resuelto, la frase de
        // siempre.
        // Con una solicitud abierta el botón cuenta en qué está: buscando,
        // y dónde. Tocarlo reabre esa consulta.
        let title = searchingCategoryKey != nil
            ? (destinationName.map { "Buscando buddies en \($0)…" } ?? "Buscando buddies…")
            : (destinationName.map { "Consultar en \($0)" } ?? "Consultar a buddies")
        return Text(title).font(BT.footnoteBold).foregroundColor(Color.ink)
    }

    private var ctaSubtitle: String? {
        if activeBuddyName != nil {
            return activeBuddySubtitle ?? "Tu buddy en \(destinationName ?? "este lugar")"
        }
        if let key = searchingCategoryKey { return CategoryCardBubble.meta(key).label }
        return nil
    }

    @ViewBuilder private var ctaLeading: some View {
        if activeBuddyName != nil {
            ZStack(alignment: .topTrailing) {
                Circle()
                    .fill(Color.surfaceRaised)
                    .frame(width: 34, height: 34)
                    .overlay {
                        if let urlStr = activeBuddyAvatarUrl, let url = URL(string: urlStr) {
                            AsyncImage(url: url) { img in
                                img.resizable().scaledToFill()
                            } placeholder: { Color.surfaceRaised }
                            .frame(width: 34, height: 34)
                            .clipShape(Circle())
                        } else {
                            Image(systemName: "person.fill")
                                .font(.system(size: 17))
                                .foregroundStyle(Color.inkMuted)
                        }
                    }
                if activeBuddyHasUnread {
                    Circle()
                        .fill(Color.errorRed)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().strokeBorder(Color.surface, lineWidth: 1.5))
                        .offset(x: 2, y: -2)
                }
            }
        } else if searchingCategoryKey != nil {
            // En lugar del globo de chat: todavía no hay con quién hablar,
            // hay una búsqueda en curso. Mismo marco 34×34 que el avatar de
            // arriba: si el tamaño cambiara según el estado, el botón cambiaría
            // de alto y empujaría toda la pantalla de abajo.
            ProgressView()
                .progressViewStyle(.circular)
                .tint(Color.brand)
                .frame(width: 34, height: 34)
        } else {
            Image(systemName: "bubble.left.fill")
                .foregroundStyle(Color.ink)
                .frame(width: 34, height: 34)
        }
    }

    @ViewBuilder private var ctaTrailing: some View {
        // La flecha se queda también mientras se busca: el botón sigue
        // abriendo la consulta (el indicador de carga ya va a la izquierda).
        ZStack {
            Circle().fill(Color.brand).frame(width: 30, height: 30)
            Image(systemName: "arrow.right")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
        }
    }

    /// Tres cards vacías con la geometría real del carrusel: mismo ancho, alto,
    /// separación y el mismo salto de escala en la del medio. No es una barra
    /// gris genérica — la silueta ya dice "acá van a aparecer fotos".
    private var exploreSkeleton: some View {
        VStack(spacing: 0) {
            // La misma silueta que la tarjeta real: una foto a sangre que toma
            // el alto libre, el chip de la distancia arriba a la izquierda y
            // las dos líneas de la ficha abajo. Las piezas van en un tono más
            // oscuro que el bloque: con el mismo color eran invisibles y el
            // esqueleto se leía como una mancha vacía.
            Rectangle()
                // Un tono medio y cálido, no el gris de las secciones: la
                // tarjeta real es una FOTO, y un bloque casi del color del
                // fondo se leía como un hueco en la pantalla.
                .fill(Color.inkFaint.opacity(0.45))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topLeading) {
                    Capsule()
                        .fill(.white.opacity(0.75))
                        .frame(width: 104, height: 20)
                        .padding(10)
                }
                .overlay(alignment: .bottomLeading) {
                    // En blanco, como el texto real sobre la foto.
                    VStack(alignment: .leading, spacing: 7) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(.white.opacity(0.85))
                            .frame(width: 148, height: 16)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(.white.opacity(0.6))
                            .frame(width: 206, height: 11)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
                .clipped()
                .layoutPriority(0)

        }
        // Solo el botón se redacta: el bloque de la foto ya es un esqueleto
        // dibujado a mano y redactarlo apagaba sus piezas.
        
    }

    // MARK: – Explora {ciudad} (carrusel de fotos reales)
    // Reemplaza la grilla de categorías cuando hay lugares documentados por
    // buddies. La categoría se sigue pidiendo — solo cambia CUÁNDO: ya no es
    // lo primero que ve el usuario, nace después de que un lugar le llamó la
    // atención. El botón de abajo todavía no dispara ninguna acción.
    /// Fotos sueltas, no agrupadas por lugar — si "El Encanto" tiene 3 fotos,
    /// el carrusel muestra 3 tarjetas, no 1 tarjeta con 3 fotos adentro.
    /// Las fotos de CADA lugar, en el orden que llega del backend (la visita
    /// más nueva primero). Es la materia prima del ranking, no lo que se ve.
    private var fotosPorLugar: [[ExplorePhoto]] {
        placeCards.map { place -> [ExplorePhoto] in
            // coverPhotos manda: es la única fuente que sabe de quién es CADA
            // foto. Con coverUrls todas se firmaban con coverAuthorName, el
            // autor de la última — Cafetería Rosal salía "Angie" en las dos
            // fotos aunque una es de Keyla.
            if let fotos = place.coverPhotos, !fotos.isEmpty {
                return fotos.enumerated().map { i, f in
                    ExplorePhoto(id: "\(place.id)-\(i)", url: f.url, place: place,
                                 authorName: f.authorName, authorAvatarUrl: f.authorAvatarUrl)
                }
            }
            let urls = (place.coverUrls?.isEmpty == false ? place.coverUrls! : [place.coverUrl].compactMap { $0 })
            return urls.enumerated().map { i, url in
                ExplorePhoto(id: "\(place.id)-\(i)", url: url, place: place,
                             authorName: place.coverAuthorName, authorAvatarUrl: place.coverAuthorAvatarUrl)
            }
        }
    }

    /// Lo que el feed muestra, ya rankeado (ver FeedRanking). Es ESTADO y no
    /// una propiedad calculada a propósito: se rehace solo cuando cambia el
    /// contexto —otro conjunto de lugares o un orden de cercanía distinto—, no
    /// en cada repintado ni con cada fix del GPS.
    private var explorePhotos: [ExplorePhoto] { feedSecuencia }

    /// Firma del contexto: qué lugares hay, en qué orden y con cuántas fotos.
    /// Cambia cuando el usuario se movió lo bastante como para que el orden de
    /// cercanía cambie (los cubos de 10 m de stableOrder ya filtran el ruido
    /// del GPS) o cuando aparece o desaparece un lugar. Un fix que no cambia
    /// nada de esto deja el feed intacto.
    private var feedContexto: String {
        placeCards.map { "\($0.id):\(($0.coverPhotos?.count ?? $0.coverUrls?.count ?? 1))" }
            .joined(separator: "|")
            // Con Google activo, qué lugares de la comunidad cuentan como "cerca".
            + "|c:" + (descubrimiento.isEmpty ? "" : placeCards.filter(estaCercaDelUsuario).map(\.id).joined(separator: ","))
            // Llegan lugares de Google (o se renuevan): hay que rehacer la mezcla.
            + "|g:" + descubrimiento.map(\.id).joined(separator: ",")
    }

    /// Distancia REAL del lugar a donde está el usuario ahora (la que mandó el
    /// servidor puede ser de otra ubicación si se movió).
    private func estaCercaDelUsuario(_ p: APIPlaceCard) -> Bool {
        if let la = discoverLat, let lo = discoverLng, let pla = p.lat, let plo = p.lng {
            let metros = CLLocation(latitude: la, longitude: lo).distance(from: CLLocation(latitude: pla, longitude: plo))
            return GoogleDiscoverSupport.estaCerca(distanciaMetros: Int(metros))
        }
        return GoogleDiscoverSupport.estaCerca(distanciaMetros: p.distanceMeters)
    }

    /// Con descubrimiento de Google activo, el Inicio enseña lo que hay POR AQUÍ:
    /// se quitan las recomendaciones de la comunidad a más de 10 km (un café a 409 km
    /// no es "cerca"). Si no queda ninguna, Google llena el feed. Sin Google (apagado,
    /// no tester, fallo) NO se filtra nada: el Inicio es exactamente el de siempre.
    private func comunidadCercana(_ porLugar: [[ExplorePhoto]]) -> [[ExplorePhoto]] {
        guard !descubrimiento.isEmpty else { return porLugar }
        return porLugar.filter { grupo in grupo.first.map { estaCercaDelUsuario($0.place) } ?? false }
    }

    /// Una tarjeta por lugar de Google (su primera foto; las demás se ven en la
    /// hoja de detalle). El "lugar" es el id con prefijo google:, que no puede
    /// chocar con el de un Spot.
    private var fotosGoogle: [ExplorePhoto] {
        descubrimiento.compactMap { item in
            guard let foto = item.photos.first else { return nil }
            let card = APIPlaceCard(
                id: item.id, name: item.name, destinationId: nil, destinationName: nil,
                lat: item.lat, lng: item.lng, distanceMeters: item.distanceMeters,
                coverUrl: nil, coverUrls: nil, coverPhotos: nil,
                coverAuthorName: nil, coverAuthorAvatarUrl: nil,
                category: item.category, photoCount: 0, isNew: false, buddyCount: 0, buddies: [],
                googlePlaceId: item.placeId
            )
            return ExplorePhoto(id: "\(item.id)-0", url: foto.imagePath, place: card,
                                authorName: nil, authorAvatarUrl: nil, google: item)
        }
    }

    @Environment(\.openURL) private var openURL

    /// La tarjeta que está a la vista (a la que se refieren las acciones del riel).
    private var tarjetaActiva: ExplorePhoto? {
        explorePhotos.first { $0.id == carouselCenterId } ?? explorePhotos.first
    }

    /// Lo que antes decía el botón "Consultar": con buddy asignado abre SU chat;
    /// si no, empieza la consulta. Mismas dos acciones que consultCTA.
    private var tituloBuddyRiel: String {
        if activeBuddyName != nil { return activeBuddyHasUnread ? "Chat (nuevo)" : "Chat" }
        if searchingCategoryKey != nil { return "Buscando" }
        return "Pedir buddy"
    }

    /// Acciones de la tarjeta activa. Solo texto, sin iconos.
    @ViewBuilder private var accionesRiel: some View {
        if let t = tarjetaActiva {
            VStack(alignment: .trailing, spacing: 8) {
                // Perfil: el MISMO perfil del lugar (la guía con el mapa). Una tarjeta de
                // Google no tiene destino: la hoja cae a un mapa con el punto.
                if let abrir = onOpenPlace {
                    AccionRielBoton(titulo: "Perfil") { Haptic.light(); abrir(t.place) }
                }
                AccionRielBoton(titulo: tituloBuddyRiel, destacado: true) {
                    Haptic.medium()
                    if activeBuddyName != nil { onOpenBuddyChat?() } else { onStartConversation?() }
                }
                // Único camino a Google Maps: una acción explícita, solo en lo de Google.
                if let g = t.google, let url = GoogleMapsLink.openableURL(g.googleMapsUrl) {
                    AccionRielBoton(titulo: "Google Maps") { Haptic.light(); openURL(url) }
                }
            }
            .padding(.trailing, 12)
            .padding(.bottom, 16)
        }
    }

    private var claveDescubrimiento: String {
        guard let la = discoverLat, let lo = discoverLng else { return "sin-ubicacion" }
        return String(format: "%.2f,%.2f", la, lo)
    }

    /// Pide los lugares de Google. Cualquier fallo se ignora: el Inicio sigue con
    /// la comunidad exactamente como antes.
    private func cargarDescubrimiento() async {
        guard !descubrimientoApagado, let lat = discoverLat, let lng = discoverLng else { return }
        // Primero que se pinte el Inicio: Google nunca compite con el arranque.
        try? await Task.sleep(nanoseconds: UInt64(GoogleDiscoverSupport.esperaTrasPintarSegundos * 1_000_000_000))
        guard !Task.isCancelled else { return }
        let ahora = Date()
        guard GoogleDiscoverSupport.debeBuscar(ultima: descubrimientoUltima, lat: lat, lng: lng, ahora: ahora) else { return }

        // Con lo que quedó de otra zona: fuera lo que ya no está a ≤ 10 km de aquí.
        let aqui = CLLocation(latitude: lat, longitude: lng)
        descubrimiento = descubrimiento.filter {
            CLLocation(latitude: $0.lat, longitude: $0.lng).distance(from: aqui) <= Double(GoogleDiscoverSupport.radioMetros)
        }
        do {
            let r = try await APIClient.shared.fetchGoogleDiscover(lat: lat, lng: lng)
            let validos = r.items.filter {
                GoogleDiscoverSupport.esValida(id: $0.id, name: $0.name,
                                               primeraRuta: $0.photos.first?.imagePath,
                                               distanciaMetros: $0.distanceMeters)
            }
            descubrimientoUltima = (lat, lng, ahora)
            descubrimiento = validos
        } catch APIError.server(let codigo, _) where codigo == 404 {
            descubrimientoApagado = true
            descubrimiento = []
        } catch {
            // Sin red, cuota, 5xx…: se conserva lo que hubiera y se sigue.
        }
    }

    /// Rehace la secuencia y la deja calzada con lo que se está viendo: la
    /// página activa conserva SU foto (el desfase absorbe el cambio), así que
    /// el contexto puede refrescarse sin que la tarjeta salte ni el feed
    /// vuelva a empezar por la primera foto.
    /// - Parameter manteniendoVisible: al refrescarse solo el contexto (el
    ///   usuario se movió) la tarjeta a la vista NO puede cambiar; cuando el
    ///   usuario pide otra tanda tocando el tab, sí: ahí se salta a la primera
    ///   del orden nuevo, que por la memoria de vistas no es la de recién.
    private func reconstruirFeed(manteniendoVisible: Bool = true) {
        let tRank = Date()
        // 1) La comunidad, con SU ranking (FeedRanking, invariantes I1–I5 intactas).
        let comunidad = FeedRanking.secuencia(
            porLugar: comunidadCercana(fotosPorLugar),
            id: { $0.id },
            lugar: { $0.place.id },
            recientes: FeedMemoria.shared.recientes,
        )
        // 2) Google, sin lo que la comunidad ya representa (Place ID EXACTO).
        let yaEnComunidad = Set(placeCards.compactMap(\.googlePlaceId))
        let google = FeedMix.descartandoRepetidos(
            google: fotosGoogle,
            placeId: { $0.google?.placeId ?? "" },
            enComunidad: yaEnComunidad
        )
        // 3) Mezcla determinista: 3 de la comunidad primero, luego 2:1, Google ≤ 1/3.
        let nueva = FeedMix.mezclar(comunidad: comunidad, google: google)
        guard !nueva.isEmpty else {
            feedSecuencia = []
            carouselCenterId = nil
            return
        }
        let actual = manteniendoVisible ? carouselCenterId : nil
        feedSecuencia = nueva
        if let actual, let destino = nueva.firstIndex(where: { $0.id == actual }) {
            // page + desfase ≡ destino (mod n)
            let n = nueva.count
            let pagina = feedPosicion
            feedDesfase = ((destino - pagina) % n + n) % n
        } else {
            // La página no se mueve (moverla sería un scroll a la vista); lo
            // que se corre es el desfase, de modo que esta página pase a ser
            // la primera del orden nuevo.
            let n = nueva.count
            let pagina = feedPosicion
            feedDesfase = ((-pagina) % n + n) % n
            carouselCenterId = nueva[feedIndexWrapped(pagina + feedDesfase)].id
        }
        // La tarjeta que queda a la vista también cuenta como vista: si no, la
        // primera del feed (que nadie "asienta", ya está ahí) sería la única
        // que podría repetirse de una al rehacer el orden.
        if let visible = feedFoto(en: feedPosicion), !visible.esGoogle {
            FeedMemoria.shared.registrar(fotoId: visible.id)
        }
        dlog("⏱️ [tiempo] ranking \(Cronometro.ms(desde: tRank))ms → \(nueva.count) fotos")
        if !feedPrimeraMedida, !nueva.isEmpty {
            feedPrimeraMedida = true
            dlog("⏱️ [tiempo] primera recomendación lista a los \(Cronometro.desdeArranque())ms del arranque")
        }
        dlog("🎞️ [feed] a la vista: \(feedFoto(en: feedPosicion)?.place.name ?? "nada")#\(feedFoto(en: feedPosicion)?.id.suffix(4) ?? "")")
        dlog("🎞️ [feed] secuencia rehecha (\(nueva.count) fotos, \(FeedMemoria.shared.recientes.count) recientes): \(nueva.prefix(5).map { "\($0.place.name)#\($0.id.suffix(1))" }.joined(separator: " → "))")
    }

    /// Tamaño BASE fijo de cada card — el escalado nunca lo toca. Si el layout
    /// dependiera del tamaño escalado (containerRelativeFrame, por ejemplo),
    /// las 3 cards terminan ocupando el mismo espacio visual y el efecto se
    /// pierde. Acá el HStack siempre reserva este ancho por card; scaleEffect +
    /// zIndex dibujan la del centro invadiendo el espacio de sus vecinas, como
    /// el carrusel destacado de la App Store.
    ///
    /// El ancho sale del alto de la foto en proporción 3:4, la de una foto
    /// vertical de teléfono. Antes era 160 fijo mientras el alto crecía por
    /// su cuenta (+15%, +10%, +10%, +10%): la foto terminó en casi 1:2, una
    /// tira delgada y alargada que recortaba la imagen original. 3:4 muestra la
    /// foto como se tomó y sigue dejando asomar a las vecinas.
    /// El alto que publica la Home (lo que de verdad queda libre); si nadie lo
    /// publica —otras pantallas que usan este composer— vale el de siempre.
    @Environment(\.exploreCardPhotoHeightOverride) private var exploreCardPhotoOverride: CGFloat?
    /// Con la Home sin scroll, el alto REAL de la fila del carrusel (lo que
    /// sobra tras el título, la disponibilidad y el botón). Medido, no estimado:
    /// cualquier cuenta a mano dejaba el botón debajo de la tab bar.
    @Environment(\.exploreFitsScreen) private var exploreFitsScreen
    /// El alto deseado; el real sale de la geometría de la fila (ver
    /// exploreCarousel) cuando la pantalla no se desplaza.
    private var exploreCardPhoto: CGFloat {
        min(exploreCardPhotoHeight, exploreCardPhotoOverride ?? .greatestFiniteMagnitude)
    }
    private var exploreCardWidth: CGFloat { exploreCardPhoto * 3 / 4 }
    // 78 y no 95: al subir el texto 15pt, esos 15 quedaron abajo como hueco.
    // La banda se recorta en lugar de bajar el texto — el aire sobrante estaba
    // al pie, no entre las líneas.
    private var exploreCardHeight: CGFloat { exploreCardPhoto }
    private var centeredExplorePlace: APIPlaceCard? {
        explorePhotos.first { $0.id == carouselCenterId }?.place
            ?? explorePhotos.first?.place
    }

    /// Índice real dentro de explorePhotos para un índice lógico cualquiera.
    /// El módulo de Swift puede dar negativo, de ahí la vuelta extra.
    private func feedIndexWrapped(_ i: Int) -> Int {
        let n = explorePhotos.count
        guard n > 0 else { return 0 }
        return ((i % n) + n) % n
    }

    /// Qué páginas se dibujan: la activa y sus vecinas, por su índice
    /// lógico. Con una sola recomendación no hay vecinas ni ciclo. Con ids
    /// lógicos, al avanzar la tarjeta que entró CONSERVA su vista (solo cambia
    /// su offset), así que no se reconstruye ni parpadea.
    /// TEMPORAL: ventana ampliada a ±2 (en vez de ±1) mientras se audita el
    /// bug del hueco en blanco — descarta que la causa sea "vecina
    /// insuficiente" y deja margen mientras se prueba el fix real (la ficha
    /// de generación de más abajo).
    private var feedPaginas: [Int] {
        explorePhotos.count <= 1 ? [feedPosicion] : [feedPosicion - 2, feedPosicion - 1, feedPosicion, feedPosicion + 1, feedPosicion + 2]
    }

    /// La foto que le toca a una página lógica, o nil si todavía no hay
    /// secuencia (el primer layout puede adelantarse al ranking).
    private func feedFoto(en pagina: Int) -> ExplorePhoto? {
        guard !explorePhotos.isEmpty else { return nil }
        return explorePhotos[feedIndexWrapped(pagina + feedDesfase)]
    }

    /// Mueve el feed una recomendación, sin gesto (acciones de accesibilidad).
    private func feedSalto(_ direccion: Int) {
        guard explorePhotos.count > 1, !feedAnimando else { return }
        feedPosicion += direccion
        feedAsentado(en: feedPosicion)
    }

    /// Puente para leer el valor REAL en pantalla de `feedBaseOffset`
    /// mientras un resorte está en curso. `animatableData` es lo único que
    /// SwiftUI actualiza con el valor interpolado cuadro a cuadro (Core
    /// Animation se lo entrega directo, sin pasar por `@State`); escribirlo
    /// en `box` deja ese valor disponible para leer fuera del ciclo de
    /// render, en el gesture handler.
    ///
    /// CRÍTICO: `body(content:)` tiene que APLICAR `value` de verdad (acá,
    /// como el `.offset` que mueve el stack). La primera versión de este
    /// tipo devolvía `content` sin tocarlo — compilaba y conformaba a
    /// `Animatable`, pero como el resultado dibujado no dependía de `value`,
    /// SwiftUI no tenía ningún motivo para interpolarlo cuadro a cuadro: el
    /// log mostraba `feedOffsetBox.value` saltando directo al destino
    /// (idéntico a `feedBaseOffset`), no al punto intermedio real. Un
    /// modificador `Animatable` solo recibe cuadros interpolados en
    /// `animatableData` mientras su salida REALMENTE se mueve con ese valor.
    private struct FeedOffsetTracker: Animatable, ViewModifier {
        var value: CGFloat
        let box: FeedOffsetBox
        var animatableData: CGFloat {
            get { value }
            set {
                value = newValue
                box.value = newValue
                dlog("🎞️ [FEED PRESENTATION] value=\(newValue)")
            }
        }
        func body(content: Content) -> some View {
            content.offset(y: value)
        }
    }

    /// Paginado vertical: un gesto, una recomendación. El arrastre sigue al
    /// dedo 1:1, sin animación de por medio — la animación entra SOLO al
    /// soltar, una vez, hacia el destino ya decidido. Nunca queda a medio
    /// camino, y un gesto nuevo puede interrumpir uno que se está asentando
    /// sin esperar ni saltar.
    private func feedGesto(paso: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { valor in
                guard !zoomState.isZooming else { return }
                // Arrastre dominante horizontal: no es de este feed.
                guard abs(valor.translation.height) > abs(valor.translation.width) else { return }
                let factor: CGFloat = explorePhotos.count <= 1 ? 0.25 : 1
                let crudo = valor.translation.height * factor
                let esPrimerCuadro = feedDragAnchor == nil
                if feedDragAnchor == nil {
                    // Diagnóstico pedido: capturar el estado exacto ANTES
                    // de tocar nada, en el instante en que este gesto nuevo
                    // arranca sobre un asentado que podría seguir en vuelo.
                    dlog("🎞️ [FEED INTERRUPT] tokenNuevo=\(feedGestureToken + 1) pagina=\(feedPosicion) feedBaseOffset=\(feedBaseOffset) feedDragTranslation=\(feedDragTranslation) feedOffsetBoxValue=\(feedOffsetBox.value) targetOffset=\(feedTargetOffset) feedAnimando=\(feedAnimando)")
                    // Arranca un gesto FÍSICO nuevo.
                    feedGestureToken += 1
                    // Si había un asentado en curso, NUNCA se compromete
                    // feedPosicion por el simple hecho de que empiece un
                    // gesto nuevo — feedPosicion es la página lógica
                    // asentada y solo cambia cuando UN gesto completa SU
                    // propio asentado (más abajo, en el completion), CON
                    // UNA excepción angosta: si el resorte interrumpido ya
                    // estaba a un puñado de píxeles de su destino (ver
                    // "near-target commit" abajo), se considera visualmente
                    // asentado y se comete de inmediato — así una racha de
                    // swipes rápidos en la misma dirección no se queda
                    // rebotando sin avanzar nunca de página. Un asentado
                    // interrumpido que NO calificó pierde dueño de
                    // inmediato: el token ya cambió, así que cuando su
                    // completion dispare (más tarde, con
                    // `.logicallyComplete`) el guard de generación lo va a
                    // descartar sin tocar nada.
                    let wasAnimando = feedAnimando
                    feedAnimando = false
                    // REBASE, no fusión: `feedOffsetBox.value` es el valor
                    // REALMENTE dibujado de feedBaseOffset cuadro a cuadro
                    // (ver FeedOffsetTracker) — si había un resorte en
                    // curso, esto es el punto intermedio de verdad, nunca
                    // su destino final.
                    let presentation = feedOffsetBox.value
                    let target = feedTargetOffset
                    let remaining = abs(target - presentation)
                    let commitThreshold: CGFloat = 12
                    let shouldCommit = wasAnimando && remaining <= commitThreshold
                    dlog("🎞️ [FEED INTERRUPT COMMIT CHECK] presentation=\(presentation) target=\(target) remaining=\(remaining) shouldCommit=\(shouldCommit)")
                    if shouldCommit {
                        // El resorte interrumpido ya estaba a `remaining`
                        // píxeles de `target` — visualmente indistinguible
                        // de haber terminado. La dirección viene SOLO del
                        // `target` de ESE asentado (nunca del gesto nuevo
                        // que recién arranca), así que esto no puede
                        // reintroducir el bug de commit en dirección
                        // equivocada que motivó remover el commit-through
                        // original: acá no hay ambigüedad de dirección,
                        // solo se reconoce un resorte que ya llegó.
                        let oldPagina = feedPosicion
                        let direction = target < 0 ? 1 : -1
                        feedPosicion += direction
                        feedBaseOffset = 0
                        feedDragTranslation = 0
                        dlog("🎞️ [FEED INTERRUPT COMMIT] oldPagina=\(oldPagina) newPagina=\(feedPosicion) direction=\(direction) presentation=\(presentation) target=\(target) remaining=\(remaining)")
                        feedAsentado(en: feedPosicion)
                        feedDragAnchor = -crudo
                        dlog("🎞️ [FEED GESTURE START] token=\(feedGestureToken) pagina=\(feedPosicion) anchor=\(feedDragAnchor ?? 0) visualAlAgarrar=0.0 paso=\(paso) ventana=\(feedPaginas)")
                    } else {
                        // La corrección: `feedBaseOffset` se fija
                        // DIRECTAMENTE a esa presentación (asignación
                        // puntual, no animada) y `feedDragTranslation`
                        // arranca en 0 — NUNCA se suma la presentación
                        // adentro de feedDragTranslation, porque entonces
                        // el próximo cuadro la tarjeta se dibuja con
                        // presentación + presentación + delta del dedo (el
                        // salto al doble que se veía). A partir de acá el
                        // invariante es `feedBaseOffset == presentación
                        // congelada` y `feedDragTranslation == delta crudo
                        // del dedo desde este instante`, sin mezclar ambas
                        // cosas en una sola propiedad.
                        dlog("🎞️ [FEED REBASE] presentationBefore=\(presentation) oldBase=\(feedBaseOffset) oldDrag=\(feedDragTranslation) newBase=\(presentation) newDrag=0.0")
                        feedBaseOffset = presentation
                        feedDragTranslation = 0
                        feedDragAnchor = -crudo
                        dlog("🎞️ [FEED GESTURE START] token=\(feedGestureToken) pagina=\(feedPosicion) anchor=\(feedDragAnchor ?? 0) visualAlAgarrar=\(presentation) paso=\(paso) ventana=\(feedPaginas)")
                    }
                }
                let base = feedDragAnchor ?? 0
                // El acotado tiene que ser sobre el TOTAL visible
                // (feedBaseOffset + arrastre), no sobre el arrastre solo.
                // Motivo: cuando un gesto nuevo rebasa a mitad de un
                // asentado (ver [FEED REBASE] arriba), feedBaseOffset ya
                // arranca con parte del camino recorrido — por ejemplo
                // -506 de un target de -534. Si acá se acota SOLO
                // `base + crudo` a ±paso, el dedo recibe un rango fresco
                // completo de ±paso encima de un feedBaseOffset que ya
                // estaba casi en destino, y el total (feedBaseOffset +
                // feedDragTranslation) se va mucho más allá de una página
                // (se vieron casos de -703 con target -534.67). Ese
                // sobretiro es lo que después obliga al resorte a viajar
                // de vuelta desde -703 hasta -534, y se siente como
                // rebote/pegajoso en swipes rápidos consecutivos. Acotando
                // el TOTAL a ±paso, la tarjeta nunca se dibuja más allá de
                // una página de distancia sin importar cuánto había
                // avanzado ya feedBaseOffset — sin tocar paso, el umbral
                // de commit, ni la dirección (que sigue viniendo solo del
                // target del asentado interrumpido).
                let totalCrudo = feedBaseOffset + base + crudo
                let totalAcotado = max(-paso, min(paso, totalCrudo))
                feedDragTranslation = totalAcotado - feedBaseOffset
                dlog("🎞️ [FEED DRAG] token=\(feedGestureToken) pagina=\(feedPosicion) anchor=\(base) translation=\(valor.translation.height) visualOffset=\(feedBaseOffset + feedDragTranslation)")
                if esPrimerCuadro {
                    dlog("🎞️ [FEED FIRST DRAG] presentationAtStart=\(feedBaseOffset) translation=\(valor.translation.height) visualOffset=\(feedBaseOffset + feedDragTranslation)")
                }
            }
            .onEnded { valor in
                feedDragAnchor = nil
                guard !zoomState.isZooming else { return }
                // predictedEndTranslation ya combina distancia y velocidad
                // (Apple extrapola dónde terminaría el pan si desacelerara
                // con normalidad): un flick corto y rápido cruza el umbral
                // igual que un arrastre largo y lento. No hace falta un
                // cálculo de velocidad aparte.
                let recorrido = valor.predictedEndTranslation.height
                let umbral = paso / 5
                let direccion = explorePhotos.count > 1 && abs(recorrido) > umbral
                    ? (recorrido < 0 ? 1 : -1)
                    : 0
                // Migración de un solo golpe: la posición visual TOTAL en
                // este instante es feedBaseOffset (la presentación con la
                // que arrancó este gesto, congelada desde el rebase de
                // arriba) MÁS feedDragTranslation (lo que se movió el dedo
                // desde entonces) — ya no es solo feedDragTranslation,
                // porque feedBaseOffset dejó de estar fijo en 0 durante el
                // arrastre. Esa suma pasa a ser el nuevo punto de partida
                // de feedBaseOffset (asignación directa, sin animar — la
                // suma no cambia, así que no se ve), y feedDragTranslation
                // queda en 0 y NO vuelve a tocarse hasta el siguiente
                // gesto. De acá en más, SOLO feedBaseOffset se mueve, y
                // SOLO vía withAnimation: las dos propiedades nunca se
                // animan a la vez ni se escriben por-frame a la vez.
                let remanente = feedBaseOffset + feedDragTranslation
                feedBaseOffset = remanente
                feedDragTranslation = 0
                guard direccion != 0 else {
                    // Mismo caso degenerado que abajo: si el arrastre ya
                    // volvió exactamente a 0 (por ejemplo, el acotado por
                    // TOTAL de más arriba lo dejó ahí), animar 0 → 0 no
                    // mueve nada y feedOffsetBox nunca se resincroniza.
                    guard abs(feedBaseOffset) > 0.01 else {
                        feedOffsetBox.value = 0
                        return
                    }
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { feedBaseOffset = 0 }
                    return
                }
                // La ficha de ESTE asentado: se compara contra la actual
                // dentro del completion, más abajo.
                let miToken = feedGestureToken
                let destino = -CGFloat(direccion) * paso
                // Caso degenerado: el acotado por TOTAL de [FEED DRAG] ya
                // puede haber dejado `remanente` clavado exactamente en
                // `destino` (el dedo arrastró hasta saturar ±paso, que es
                // justo el mismo valor al que este asentado apuntaría).
                // Si eso pasa, `withAnimation { feedBaseOffset = destino }`
                // anima un valor a SÍ MISMO — SwiftUI no interpola nada
                // (no hay distancia), así que el setter de
                // `animatableData` NUNCA se llama, y con él nunca se llama
                // tampoco la única línea que sincroniza feedOffsetBox.
                // Resultado observado: feedOffsetBox queda congelado para
                // siempre en el último valor animado de verdad, y CADA
                // gesto futuro rebasa sobre ese número viejo — el feed
                // "pierde su efecto normal" tras muchos swipes rápidos.
                // La corrección: si no hay distancia que animar, resolver
                // el asentado directo acá mismo (igual que el completion
                // de abajo) y sincronizar el box a mano, ya que nadie más
                // lo va a hacer.
                guard abs(remanente - destino) > 0.01 else {
                    dlog("🎞️ [FEED SETTLE INSTANT] token=\(feedGestureToken) pagina=\(feedPosicion) destino=\(destino) remanente=\(remanente) — sin distancia que animar, resuelvo directo y resincronizo feedOffsetBox")
                    feedPosicion += direccion
                    feedBaseOffset = 0
                    feedDragTranslation = 0
                    feedOffsetBox.value = 0
                    feedAnimando = false
                    feedAsentado(en: feedPosicion)
                    return
                }
                feedAnimando = true
                feedTargetOffset = destino
                dlog("🎞️ [FEED SETTLE START] token=\(miToken) pagina=\(feedPosicion) translation=\(valor.translation.height) predictedEndTranslation=\(recorrido) visualOffset=\(feedBaseOffset) targetOffset=\(destino) paso=\(paso) ventana=\(feedPaginas)")
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    feedBaseOffset = destino
                } completion: {
                    // Guard de generación: si un gesto físico nuevo empezó
                    // desde que se programó ESTE asentado, feedGestureToken
                    // ya cambió. Este completion es de un asentado SUPERADO
                    // — el resorte fue cancelado sin animar en el
                    // onChanged del gesto nuevo, pero `.logicallyComplete`
                    // igual dispara este bloque más tarde. Escribir
                    // feedPosicion/feedBaseOffset acá pisaría el gesto en
                    // curso con datos viejos. Se descarta sin tocar nada —
                    // el gesto vigente ya es dueño del estado.
                    guard feedGestureToken == miToken else {
                        dlog("🎞️ [FEED SETTLE COMPLETE] token=\(miToken) DESCARTADO (generación actual=\(feedGestureToken)) — asentado superado por un gesto nuevo, no se toca el estado")
                        return
                    }
                    // Se dispara con la finalización REAL del resorte (no una
                    // espera fija adivinada). La tarjeta que entró pasa a ser
                    // la activa y el desplazamiento vuelve a cero en la misma
                    // pasada, sin animación: el dibujo es idéntico al último
                    // frame del resorte, así que el cambio no se ve.
                    feedPosicion += direccion
                    feedBaseOffset = 0
                    feedAnimando = false
                    dlog("🎞️ [FEED SETTLE COMPLETE] token=\(miToken) pagina=\(feedPosicion) visualOffset=\(feedBaseOffset + feedDragTranslation) ventana=\(feedPaginas)")
                    feedAsentado(en: feedPosicion)
                }
            }
    }

    /// Las fotos de al lado de la activa, ARRIBA y ABAJO. Solo se precargaba
    /// hacia adelante, así que el primer gesto hacia abajo tenía que leer del
    /// disco con el dedo en la pantalla y se sentía lento.
    private func precargarVecinas() {
        guard !explorePhotos.isEmpty else { return }
        let pagina = feedPosicion
        ImagePrefetcher.prefetch([0, 1, -1, 2, -2].map {
            explorePhotos[feedIndexWrapped(pagina + feedDesfase + $0)]
        }.filter { !$0.esGoogle }.map(\.url))   // las de Google NO van a disco
    }

    /// Al asentarse en una recomendación: se fija la activa y se piden
    /// las fotos vecinas para que la siguiente ya esté lista.
    private func feedAsentado(en pagina: Int) {
        guard !explorePhotos.isEmpty else { return }
        guard let foto = feedFoto(en: pagina) else { return }
        dlog("🎞️ [feed] asentado pagina=\(pagina) → \(foto.place.name)")
        if carouselCenterId != foto.id {
            carouselCenterId = foto.id
            Haptic.select()
        }
        // Solo lo que el usuario vio DE VERDAD (página asentada) cuenta como
        // visto; cruzar el visor no basta.
        if !foto.esGoogle { FeedMemoria.shared.registrar(fotoId: foto.id) }

        // Solo fotos de la comunidad: ImagePrefetcher escribe a DISCO y el
        // contenido de Google no puede guardarse. Las de Google se bajan a
        // memoria cuando su tarjeta entra en la ventana de páginas.
        ImagePrefetcher.prefetch([1, -1, 2, -2].map {
            explorePhotos[feedIndexWrapped(pagina + feedDesfase + $0)]
        }.filter { !$0.esGoogle }.map(\.url))
    }

    private var exploreCarousel: some View {
        // spacing: 0 con paddings explícitos. Con un spacing uniforme de 14 los
        // tres elementos quedaban equidistantes y el cerebro los leía como
        // hermanos sueltos — de ahí que el carrusel pareciera un componente
        // aparte del botón. Escalonar 8 / 12 / 16 los agrupa en un solo bloque
        // donde el CTA es el final del recorrido, no un vecino.
        VStack(spacing: 0) {
            GeometryReader { geo in
                // La tarjeta se ajusta al VISOR, no a la pantalla: lo que sobra
                // en la fila menos la banda de la ficha. Sin porcentajes de
                // dispositivo ni compensaciones de la tab bar.
                // Sin banda de ficha y sin recuadro, la tarjeta ES la foto y
                // ocupa el visor entero, de borde a borde. La proporción la
                // resuelve el recorte de la imagen (scaledToFill), no el marco.
                let photoAlto = exploreFitsScreen ? geo.size.height : exploreCardPhoto
                let cardAlto = photoAlto
                let cardAncho = exploreFitsScreen ? geo.size.width : photoAlto * 3 / 4
                // Alto > 0: en una pasada donde la fila mide 0 (la Home se
                // está recolocando) no hay tarjeta que dibujar.
                if !explorePhotos.isEmpty, geo.size.height > 1 {
                    // Una tarjeta por gesto. El paso es lo que sea más alto, la
                    // tarjeta o el visor: la que entra y la que sale descansan
                    // SIEMPRE fuera del visor.
                    // Ajustado a la grilla FÍSICA de píxeles: geo.size.height
                    // suele traer fracciones (811.33... puntos) y, como cada
                    // tarjeta se offsetea un múltiplo EXACTO de este valor,
                    // la fracción se acumula en un hueco de subpíxel entre
                    // tarjetas. Quieto no se nota — el compositor lo redondea
                    // al dibujar — pero en un arrastre rápido, con el offset
                    // cambiando cada frame, ese hueco aparece como una línea
                    // del fondo (canvas claro) colándose entre las fotos.
                    // Redondear en PUNTOS no alcanza en pantallas @3x: hay
                    // que redondear en PÍXELES y volver a puntos.
                    let pasoBruto = max(cardAlto, geo.size.height)
                    let paso = (pasoBruto * feedDisplayScale).rounded() / feedDisplayScale
                    ZStack {
                        ForEach(feedPaginas, id: \.self) { pagina in
                            if let photo = feedFoto(en: pagina) {
                                let esActiva = pagina == feedPosicion
                                ExploreCarouselCard(
                                    photo: photo,
                                    isNearest: photo.place.id == spotsStore.nearestId,
                                    onGoogleFotos: esActiva ? { googleHoja = .fotos(photo.place) } : nil
                                )
                                    // Identidad por FOTO: sin esto el estado
                                    // interno de la tarjeta (distancia, "Estás
                                    // aquí", el pulso) se heredaba al cambiar
                                    // de lugar.
                                    .id(photo.id)
                                    // Con VoiceOver el deslizamiento vertical es
                                    // del sistema, así que cambiar de
                                    // recomendación se ofrece por el rotor.
                                    .accessibilityAction(named: "Siguiente recomendación") {
                                        feedSalto(1)
                                    }
                                    .accessibilityAction(named: "Recomendación anterior") {
                                        feedSalto(-1)
                                    }
                                    .frame(width: cardAncho, height: cardAlto)
                                    // Solo el desplazamiento ESTÁTICO por
                                    // página acá — feedBaseOffset y
                                    // feedDragTranslation se aplican una
                                    // sola vez sobre TODO el stack, más
                                    // abajo (no por tarjeta): ver por qué en
                                    // el comentario sobre el orden del
                                    // gesto vs. el offset, después del
                                    // ZStack.
                                    .offset(y: CGFloat(pagina - feedPosicion) * paso)
                                    // Tocar la foto NO abre nada: ni el mapa ni Google Maps. Las
                                    // acciones están en el riel de la derecha.
                                    .allowsHitTesting(esActiva)
                                    .accessibilityHidden(!esActiva)
                            }
                        }
                    }
                    // Cuadro a cuadro, incluso a mitad de un resorte: ver
                    // FeedOffsetTracker arriba. feedDragTranslation no
                    // anima (por-frame, directo) así que un `.offset` plano
                    // alcanza para él.
                    //
                    // CRÍTICO: este offset va en el CONTENIDO (el ZStack),
                    // nunca en la vista que lleva `.gesture()` más abajo. Si
                    // la misma vista que reconoce el `DragGesture` también
                    // se desplaza con el resorte/arrastre, su coordenada
                    // `.local` (de la que `DragGesture` calcula
                    // `translation`) se mueve con ella — el gesto persigue
                    // su propio desplazamiento y la traducción reportada se
                    // dispara sin control. `.frame(width:height:)` DESPUÉS
                    // fija un marco de tamaño y posición estables para el
                    // gesto, sin importar cuánto se desplace el contenido
                    // dentro.
                    .modifier(FeedOffsetTracker(value: feedBaseOffset, box: feedOffsetBox))
                    .offset(y: feedDragTranslation)
                    .frame(width: geo.size.width, height: geo.size.height)
                    // El gesto vive en toda la fila (no solo sobre la tarjeta)
                    // para que un arrastre que empieza al costado también pagine.
                    .contentShape(Rectangle())
                    .gesture(feedGesto(paso: paso))
                    .environment(\.exploreCardPhotoHeightOverride, photoAlto)
                    .environment(\.exploreCardWidthOverride, cardAncho)
                }
            }
            // Con la Home quieta la fila toma lo que sobra; en el resto de
            // pantallas mide exactamente una tarjeta.
            .frame(height: exploreFitsScreen ? nil : exploreCardHeight, alignment: .center)
            .frame(maxHeight: exploreFitsScreen ? .infinity : nil)
            // La tarjeta que entra y la que sale nacen y mueren fuera del visor:
            // nada se dibuja sobre el título ni sobre el botón.
            .clipped()
            .layoutPriority(0)
            .environment(\.exploreCardPhotoHeightOverride, exploreCardPhoto)
            // Riel de acciones de la tarjeta ACTIVA. Va FUERA de la pila que se
            // desplaza y por encima del gesto de paginar: un deslizamiento que
            // empieza sobre un botón lo recibe el botón, no el feed.
            .overlay(alignment: .bottomTrailing) { accionesRiel }
            // Fotos de Google Maps de la tarjeta (bajo demanda, ver GooglePlacePhotosSheet).
            .sheet(item: $googleHoja) { hoja in
                switch hoja {
                case .fotos(let lugar): GooglePlacePhotosSheet(place: lugar)
                }
            }
            // Descubrimiento con Google: DESPUÉS de pintar y sin bloquear nada.
            // Cambia la clave solo al moverse ~1 km, no con cada fix del GPS.
            .task(id: claveDescubrimiento) { await cargarDescubrimiento() }
            // Quién está al frente, para el resto de la pantalla (el CTA lee el
            // lugar centrado). initial: true lo deja resuelto desde el primer
            // layout, sin una ventana en la que nadie es el centro.
            // El contexto —qué lugares hay y en qué orden de cercanía— es lo
            // que dispara el re-ranking. No cada fix del GPS: con el ruido
            // filtrado en cubos de 10 m, un fix que no cambia el orden tampoco
            // cambia esta firma y el feed ni se entera.
            .onChange(of: feedContexto, initial: true) { _, _ in
                reconstruirFeed()
                precargarVecinas()
            }
            // Volver a tocar el tab Inicio: otra tanda, empezando por lo más
            // cerca que no se acaba de ver.
            .onChange(of: reshuffleToken) { _, _ in
                guard !explorePhotos.isEmpty else { return }
                Haptic.light()
                withAnimation(.easeInOut(duration: 0.2)) {
                    reconstruirFeed(manteniendoVisible: false)
                }
                precargarVecinas()
            }

            // Sin dots: contaban un total fijo, y el carrusel crece a medida que
            // la comunidad documenta lugares. Un contador que dice "3" mientras
            // el usuario sigue arrastrando y aparecen más se contradice solo.
            // El peek lateral ya avisa que hay más, y sin depender de cuántos.

            // La disponibilidad ya no vive acá. En el Home era un dato suelto
            // entre las fotos y el botón; donde de verdad importa es al abrir
            // la consulta, que es cuando el usuario quiere saber si hay alguien
            // al otro lado (ver PendingConversationView).

            // Sin botón "Consultar": la acción vive ahora en el riel de la tarjeta
            // activa (Perfil / Buddy / Google Maps), ver accionesRiel.
        }
    }
}

private struct ExplorePhoto: Identifiable {
    let id: String
    let url: String
    let place: APIPlaceCard
    /// Quién aportó ESTA foto — no el autor de la tarjeta del lugar.
    let authorName: String?
    let authorAvatarUrl: String?
    /// Presente solo en las tarjetas de descubrimiento con Google.
    var google: APIDiscoverItem? = nil
    var esGoogle: Bool { google != nil }
}

/// Lo que puede abrir la hoja de Google del Inicio (una sola hoja con dos casos).
private enum GoogleHoja: Identifiable {
    case fotos(APIPlaceCard)
    var id: String {
        switch self {
        case .fotos(let l): return "fotos-\(l.id)"
        }
    }
}

// MARK: – Fotos de Google Maps (Home)
//
// Solo ENRIQUECEN una tarjeta que ya existe. No crean tarjetas, no tocan el
// orden (FeedRanking) ni las fotos de la comunidad, y no se piden hasta que el
// usuario toca el botón: el Home se pinta igual con la función apagada, sin
// red o con Google caído.
//
// Contenido de Google: SOLO en memoria. Ni el modelo ni las imágenes se guardan
// en disco ni pasan por ImageCache (los términos de Google no permiten
// guardarlo). Atribución: autor de cada foto + "Google Maps" en el mismo
// contenedor, y acceso a la ficha de origen en Google Maps.

private let googleTextoGris = Color(red: 0x5E / 255, green: 0x5E / 255, blue: 0x5E / 255)   // #5E5E5E sobre blanco: 6,2:1

private struct GoogleMapsPhotosChip: View {
    let action: () -> Void
    var body: some View {
        Button(action: { Haptic.light(); action() }) {
            // "Google Maps" es una marca: sin traducir, sin cambiar mayúsculas ni partirla.
            (Text("Fotos de ") + Text(verbatim: "Google Maps"))
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(.ultraThinMaterial))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Ver fotos de Google Maps")
    }
}

/// Memoria de imágenes de Google, SOLO RAM y de vida corta (10 min): al volver a
/// una tarjeta por la que ya se pasó, o abrir la hoja de una foto que la tarjeta
/// ya bajó, no se vuelve a pedir (cada descarga se factura). Nunca va a disco, no
/// pasa por ImageCache y el sistema la vacía solo si falta memoria. Se pierde al
/// cerrar la app.
private final class GoogleImageMemory {
    static let shared = GoogleImageMemory()
    static let vidaSegundos: TimeInterval = 600

    private final class Entrada {
        let imagen: UIImage
        let fecha: Date
        init(_ imagen: UIImage, _ fecha: Date) { self.imagen = imagen; self.fecha = fecha }
    }
    private let cache = NSCache<NSString, Entrada>()
    private init() { cache.countLimit = 30 }

    func imagen(para ruta: String, ahora: Date = Date()) -> UIImage? {
        let clave = ruta as NSString
        guard let e = cache.object(forKey: clave) else { return nil }
        guard ahora.timeIntervalSince(e.fecha) < Self.vidaSegundos else {
            cache.removeObject(forKey: clave)
            return nil
        }
        return e.imagen
    }

    func guardar(_ imagen: UIImage, para ruta: String) {
        cache.setObject(Entrada(imagen, Date()), forKey: ruta as NSString)
    }
}

/// Una imagen de Google en memoria (ver APIClient.fetchGooglePhotoData).
private struct GoogleMemoryImage: View {
    let imagePath: String
    /// true = llena el marco (tarjeta del feed); false = se ve entera (hoja).
    var llenar: Bool = false
    @State private var image: UIImage?
    @State private var fallo = false

    init(imagePath: String, llenar: Bool = false) {
        self.imagePath = imagePath
        self.llenar = llenar
        // Si ya se bajó hace poco, aparece al instante y sin pedir nada.
        _image = State(initialValue: GoogleImageMemory.shared.imagen(para: imagePath))
    }

    var body: some View {
        ZStack {
            Color(white: 0.94)
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: llenar ? .fill : .fit)
            } else if fallo {
                Text("No se pudo cargar la foto")
                    .font(.system(size: 13)).foregroundStyle(googleTextoGris)
            } else {
                ProgressView()
            }
        }
        .task(id: imagePath) {
            if let hit = GoogleImageMemory.shared.imagen(para: imagePath) { image = hit; fallo = false; return }
            image = nil; fallo = false
            do {
                let data = try await APIClient.shared.fetchGooglePhotoData(imagePath: imagePath)
                if let ui = UIImage(data: data) {
                    GoogleImageMemory.shared.guardar(ui, para: imagePath)
                    image = ui
                } else { fallo = true }
            } catch { fallo = true }
        }
    }
}

/// Botón de texto del riel de acciones de la tarjeta.
private struct AccionRielBoton: View {
    let titulo: String
    var destacado: Bool = false
    let accion: () -> Void
    var body: some View {
        Button(action: accion) {
            // verbatim: "Google Maps" es una marca (sin traducir ni cambiar mayúsculas).
            Text(verbatim: titulo)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(destacado ? Color.white : Color.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background {
                    if destacado { Capsule().fill(Color.brand) }
                    else { Capsule().fill(.ultraThinMaterial) }
                }
        }
        .buttonStyle(.plain)
    }
}

/// Logo OFICIAL de Google Maps (paquete "Google Maps attribution assets"), sin
/// modificar: mismo archivo, misma proporción, a su tamaño nativo (@1x en puntos).
///   · sobreFoto   → versión con contorno oscuro (fondos con fotos)
///   · sobreBlanco → versión gris oscuro (fondo liso blanco)
private struct GoogleMapsLogo: View {
    enum Variante { case sobreFoto, sobreBlanco }
    let variante: Variante
    var body: some View {
        Image(variante == .sobreFoto ? "GoogleMapsLogoOnPhoto" : "GoogleMapsLogoOnWhite")
            .resizable()
            .scaledToFit()
            .frame(width: variante == .sobreFoto ? 105 : 98, height: variante == .sobreFoto ? 22 : 18)
            .accessibilityLabel("Google Maps")
    }
}

private struct GooglePlacePhotosSheet: View {
    let place: APIPlaceCard
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private enum Estado { case cargando, listo(APIGooglePlacePhotos), vacio, fallo }
    @State private var estado: Estado = .cargando

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(place.name)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Button("Cerrar") { dismiss() }
            }
            .padding(16)

            switch estado {
            case .cargando:
                Spacer(); ProgressView(); Spacer()
            case .vacio:
                mensaje("Este lugar no tiene fotos en Google Maps.")
            case .fallo:
                mensaje("No pudimos cargar las fotos de Google Maps ahora. Las fotos de la comunidad siguen en la tarjeta.")
            case .listo(let datos):
                contenido(datos)
            }
        }
        .foregroundStyle(Color(red: 0x1F / 255, green: 0x1F / 255, blue: 0x1F / 255))
        .background(Color.white.ignoresSafeArea())
        // Fondo claro fijo: el gris de la atribución (#5E5E5E) solo cumple el
        // contraste de Google (4,5:1) sobre blanco.
        .preferredColorScheme(.light)
        .presentationDetents([.large])
        .task { await cargar() }
    }

    private func mensaje(_ texto: String) -> some View {
        VStack { Spacer()
            Text(texto).font(.system(size: 14)).foregroundStyle(googleTextoGris)
                .multilineTextAlignment(.center).padding(.horizontal, 32)
            Spacer() }
    }

    private func contenido(_ datos: APIGooglePlacePhotos) -> some View {
        VStack(spacing: 12) {
            TabView {
                ForEach(datos.photos) { foto in
                    VStack(spacing: 8) {
                        GoogleMemoryImage(imagePath: foto.imagePath)
                            .frame(maxWidth: .infinity)
                            .frame(height: 380)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        // Crédito pegado a SU foto + marca, en el mismo contenedor.
                        HStack(alignment: .firstTextBaseline) {
                            credito(foto.authors)
                            Spacer(minLength: 8)
                            Text(verbatim: "Google Maps")
                                .font(.system(size: 13, weight: .regular))
                                .foregroundStyle(googleTextoGris)
                                .lineLimit(1)
                                .fixedSize()
                                .accessibilityLabel("Google Maps")
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: datos.photos.count > 1 ? .automatic : .never))

            // Foto de origen: la ficha del lugar en Google Maps.
            if let url = GoogleMapsLink.openableURL(datos.googleMapsUrl) {
                Button { openURL(url) } label: {
                    (Text("Ver en ") + Text(verbatim: "Google Maps"))
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
    }

    @ViewBuilder
    private func credito(_ autores: [APIGooglePhotoAuthor]) -> some View {
        if let linea = GooglePhotoSupport.creditLine(autores.map(\.name)) {
            if let url = GooglePhotoSupport.openableAuthorURL(autores.first?.uri) {
                Button { openURL(url) } label: {
                    Text(linea).font(.system(size: 13)).underline().lineLimit(1)
                }
                .buttonStyle(.plain)
                .foregroundStyle(googleTextoGris)
            } else {
                Text(linea).font(.system(size: 13)).foregroundStyle(googleTextoGris).lineLimit(1)
            }
        }
    }

    private func cargar() async {
        do {
            let datos = try await APIClient.shared.fetchGooglePlacePhotos(spotId: place.id)
            // Solo rutas de descarga del backend: lo demás se descarta.
            let validas = datos.photos.filter { GooglePhotoSupport.isValidImagePath($0.imagePath) }
            estado = validas.isEmpty
                ? .vacio
                : .listo(APIGooglePlacePhotos(photos: validas, attribution: datos.attribution, googleMapsUrl: datos.googleMapsUrl))
        } catch {
            estado = .fallo
        }
    }
}

// MARK: – Conversación pendiente (antes de que exista un match)

/// Lo que se ve en el hilo antes de que haya un buddy asignado.
///
/// El backend no tiene dónde guardar nada todavía —los mensajes se piden por
/// `GET /messages/{matchId}` y no hay match—, así que estos elementos son
/// locales y efímeros: son el andamiaje del momento de espera, no historial.
/// Al llegar el match, el hilo real los reemplaza.
///
/// Deliberadamente NO es una lista de "estados" sino de eventos: la
/// conversación no cambia de modo, va acumulando cosas que pasaron.
enum ChatItem: Identifiable {
    /// Línea del sistema: sin remitente, sin avatar, sin burbuja. La app guía
    /// el proceso; nunca simula ser una persona conversando.
    case system(id: String, text: String, footnote: String? = nil)
    /// Lo que el usuario ya "dijo" pero todavía no se pudo enviar porque no
    /// existe el hilo. Se renderiza igual que el mensaje real que lo va a
    /// reemplazar, para que la llegada del match no mute nada en pantalla.
    case pendingCategory(String)

    var id: String {
        switch self {
        case .system(let id, _, _): return "sys-\(id)"
        case .pendingCategory(let key): return "pending-cat-\(key)"
        }
    }
}

/// Línea de sistema al estilo de los avisos de iMessage ("Fulano empezó a
/// compartir su ubicación"): centrada y discreta. No es alguien hablando.
private struct SystemLine: View {
    let text: String
    var footnote: String? = nil

    var body: some View {
        VStack(spacing: 3) {
            Text(text)
                .font(BT.caption1)
                .foregroundStyle(Color.inkMuted)
            if let footnote {
                // La ansiedad de esperar viene de no saber cuánto.
                Text(footnote)
                    .font(BT.caption2)
                    .foregroundStyle(Color.inkMuted.opacity(0.7))
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Spacing.edge)
        .padding(.vertical, 10)
    }
}

/// Extraída de BuddyChatView para que la tarjeta optimista de la conversación
/// pendiente y el mensaje `category_card:` real sean literalmente el mismo
/// componente. Así, cuando llega el match y el servidor devuelve el mensaje de
/// verdad, no hay ni un pixel de diferencia: el reemplazo es invisible.
struct CategoryCardBubble: View {
    let key: String
    var isMe: Bool = true

    static func meta(_ key: String) -> (icon: String, label: String, subtitle: String) {
        switch key {
        case "transport":       return ("car.fill",            "Transporte",  "Rutas y movilidad")
        case "food":            return ("cup.and.saucer.fill", "Comer",       "Restaurantes y sabores locales")
        case "shopping":        return ("bag.fill",            "Compras",     "Productos locales")
        case "translation":     return ("bubble.left.fill",    "Traducir",    "Frases, señales y más")
        case "activities":      return ("figure.hiking",       "Actividades", "Tours y experiencias")
        case "accommodation":   return ("bed.double.fill",     "Alojamiento", "Hoteles y hospedajes")
        case "emergency":       return ("shield.fill",         "Seguridad",   "Emergencias y consejos")
        case "recommendations": return ("lightbulb.fill",      "Consejos",    "Recomendaciones y ayuda")
        default:                return ("questionmark",        key,           "Solicitud de ayuda")
        }
    }

    var body: some View {
        let info = Self.meta(key)
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.paleSage)
                    .frame(width: 42, height: 42)
                Image(systemName: info.icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.brand)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(isMe ? "Necesito ayuda con" : "Necesita ayuda con")
                    .font(BT.caption1)
                    .foregroundStyle(Color.inkMuted)
                Text(info.label)
                    .font(BT.footnoteBold)
                    .foregroundStyle(Color.ink)
                Text(info.subtitle)
                    .font(BT.caption1)
                    .foregroundStyle(Color.inkMuted)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.05), radius: 3, y: 1)
        .frame(maxWidth: 260, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(isMe ? "Pedí ayuda con" : "Pide ayuda con") \(info.label): \(info.subtitle)")
    }
}

/// La conversación antes de que exista un buddy. No es una pantalla de
/// búsqueda con aspecto de chat: es el mismo chat, con el sistema guiando.
///
/// El header dice DÓNDE estás, no qué está pasando — por eso muestra la marca
/// y la ciudad y no "buscando...". Lo que está ocurriendo se cuenta dentro de
/// la conversación, que es donde ocurren las cosas.
struct PendingConversationView: View {
    let destinationName: String?
    /// Cuántos buddies cubren la zona. Se dice acá, al abrir la consulta, que
    /// es cuando el usuario quiere saber si hay alguien al otro lado.
    var buddyCount: Int = 0
    let items: [ChatItem]
    /// nil mientras el usuario todavía no eligió tema — entonces el composer se
    /// reemplaza por las categorías.
    let chosenCategory: String?
    /// La solicitud espera a que aparezca un buddy (nadie cubre la zona aún).
    var enEspera: Bool = false
    let onPickCategory: (String) -> Void
    let onBack: () -> Void
    /// Cancelar es una intención consciente y vive en el menú, no como una
    /// acción suelta bajo el estado de búsqueda: ahí generaba la pregunta
    /// "¿cancelar qué, exactamente?" — ¿ya no quiero ayuda, me equivoqué,
    /// vuelvo al Home? Desde el menú la intención es inequívoca.
    var onCancelRequest: (() -> Void)? = nil

    private let categoryKeys = ["transport", "food", "shopping",
                               "activities", "accommodation", "recommendations"]

    var body: some View {
        VStack(spacing: 0) {
            header
            // Mismo banner que el chat real usa bajo el header para explicar el
            // rol de cada uno. Acá anticipa lo que va a pasar, que es lo que el
            // usuario necesita saber en este punto.
            // Antes de elegir tema el encabezado ya dice de qué va la
            // pantalla: el banner solo aparece cuando hay algo nuevo que
            // contar (a quién se está avisando).
            if chosenCategory != nil { banner }
            disponibilidad

            if chosenCategory == nil {
                // El selector va al CENTRO del chat, no anclado abajo. Como
                // fila de chips en el composer se leía como una barra de
                // herramientas; al centro y con las mismas 6 cards de siempre
                // se lee como lo único que hay que hacer ahora.
                categoryPicker
            } else {
                thread
            }

            // Ocupa el lugar del input bar, con el mismo tratamiento que la
            // barra de "Conexión cerrada": el área inferior del chat nunca
            // queda vacía, y dice por qué todavía no se puede escribir.
            // Antes de elegir tema no hay nada que explicar abajo: las
            // tarjetas del centro son la única acción.
            if chosenCategory != nil { statusBar }
        }
        .background(Color.canvas)
    }

    /// El mismo dato que antes estaba en el Home, con el mismo punto de color:
    /// verde si hay alguien que cubra la zona, arena si todavía se está
    /// buscando. "Ayudan en esta zona" y no "cerca de ti": el conteo es por
    /// COBERTURA del punto, no por distancia al buddy.
    private var textoDisponibilidad: String {
        // Sin buddies, la consulta no se ofrece a nadie (el backend la cierra
        // sin candidatos): "Buscando…" prometía una búsqueda que no ocurre.
        guard buddyCount > 0 else { return "Aún no hay buddies en esta zona" }
        return buddyCount == 1
            ? "1 buddy conoce esta zona"
            : "\(buddyCount) buddies conocen esta zona"
    }

    private var disponibilidad: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(buddyCount > 0 ? Color.onlineGreen : Color.sand)
                .frame(width: 6, height: 6)
            Text(textoDisponibilidad)
                .font(BT.footnote)
                .foregroundStyle(Color.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.edge)
        .padding(.vertical, 10)
        .background(Color.canvas)
        .overlay(alignment: .bottom) { Divider().opacity(0.5) }
    }

    private var banner: some View {
        Text(chosenCategory == nil
             ? "Cuéntanos sobre qué necesitas ayuda y buscamos a alguien que conozca \(destinationName ?? "la zona")."
             : (enEspera
                ? "Tu solicitud sigue activa en \(destinationName ?? "esta zona"). Cuando un buddy acepte, se une aquí."
                : "Estamos avisando a buddies de \(destinationName ?? "la zona"). Cuando alguien acepte, se une aquí."))
            .font(BT.caption1)
            .foregroundStyle(Color.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.edge)
            .padding(.vertical, 10)
            .background(Color.canvas)
            .overlay(alignment: .bottom) { Divider().opacity(0.5) }
    }

    private var statusBar: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                if chosenCategory == nil {
                    Text("Elige un tema para empezar")
                        .font(BT.footnote)
                        .foregroundStyle(Color.inkMuted)
                } else {
                    ProgressView().scaleEffect(0.8).tint(Color.inkMuted)
                    Text("Podrás escribir cuando un buddy se una")
                        .font(BT.footnote)
                        .foregroundStyle(Color.inkMuted)
                }
            }
            // A la vista, no solo en el menú "…": mientras se espera, poder
            // arrepentirse es lo segundo que el usuario busca.
            if chosenCategory != nil, onCancelRequest != nil {
                // Sin confirmación: cancelar es barato (se vuelve a elegir
                // tema en un toque) y el modal era un paso de más.
                Button("Cancelar solicitud") { onCancelRequest?() }
                    .font(BT.footnoteBold)
                    .foregroundStyle(Color.red)
                    .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(Color.surface)
        .overlay(alignment: .top) { Divider() }
    }

    private var categoryPicker: some View {
        VStack(spacing: Spacing.lg) {
            Spacer(minLength: 0)

            SystemLine(text: "¿Sobre qué es tu consulta?")

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(categoryKeys, id: \.self) { key in
                    let info = CategoryCardBubble.meta(key)
                    Button {
                        Haptic.medium()
                        onPickCategory(key)
                    } label: {
                        // El título va en UNA línea (encoge un poco si hace
                        // falta): sin esto "Alojamiento" se partía en
                        // "Alojamien-to". El subtítulo sí puede ocupar dos.
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Color.groupedBg)
                                    .frame(width: 40, height: 40)
                                Image(systemName: info.icon)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(Color.accent)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(info.label)
                                    .font(BT.footnoteBold)
                                    .foregroundStyle(Color.ink)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Text(info.subtitle)
                                    .font(BT.caption1)
                                    .foregroundStyle(Color.inkMuted)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.border, lineWidth: 1))
                    }
                    .buttonStyle(.pressable)
                }
            }
            .padding(.horizontal, Spacing.edge)

            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
    }

    private var thread: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 10) {
                ForEach(items) { item in
                    switch item {
                    case .system(_, let text, let footnote):
                        SystemLine(text: text, footnote: footnote)
                    case .pendingCategory(let key):
                        HStack {
                            Spacer(minLength: 40)
                            CategoryCardBubble(key: key, isMe: true)
                        }
                        .padding(.horizontal, Spacing.edge)
                    }
                }
            }
            .padding(.top, Spacing.lg)
            .frame(maxWidth: .infinity)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button { Haptic.light(); onBack() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .padding(.leading, -10)

            // Mismas medidas y tratamiento que el avatar del chat real: acá va
            // la inicial de la marca en vez de la de una persona, porque
            // todavía estás hablando con la aplicación.
            Circle()
                .fill(Color.sandLight)
                .frame(width: 38, height: 38)
                .overlay(
                    Text("B")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.sand)
                )

            VStack(alignment: .leading, spacing: 1) {
                Text(destinationName.map { "Consulta en \($0)" } ?? "Tu consulta")
                    .font(BT.headline)
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                    // Encoge un poco antes de cortar: "San Francisco" no
                    // entraba entero junto al avatar y al menú.
                    .minimumScaleFactor(0.75)
                // La ciudad ya va en el título; repetirla acá sobraba. Sin
                // buddies en la zona no hay quien responda, así que la
                // promesa no se muestra (la línea de abajo lo dice).
                if buddyCount > 0 {
                    Text("Te responde alguien de la zona")
                        .font(BT.caption1)
                        .foregroundStyle(Color.inkMuted)
                }
            }

            Spacer()

            Menu {
                Button(role: .destructive) { onCancelRequest?() } label: {
                    Label("Cancelar solicitud", systemImage: "xmark.circle")
                }
                .disabled(onCancelRequest == nil)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.ink)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Opciones de la solicitud")
        }
        .padding(.horizontal, Spacing.edge)
        .padding(.vertical, 12)
        .background(Color.surface)
        .overlay(alignment: .bottom) { Divider() }
    }

}

/// Alto de la foto, compartido por la card y por el carrusel que la mide: la
/// ficha de abajo suma su banda a este valor, así el aire del texto nunca sale
/// del espacio de la imagen.
/// Carrusel de lugares un 30% más grande que el diseño base (160×207), con
/// tope: la card central escalada (×1.22) no pasa de la mitad del alto de la
/// pantalla. En un iPhone grande crece el 30% completo; en uno chico (SE) se
/// queda en el tamaño base para que "Consultar a buddies" siga a la vista.
private let exploreSizeFactor: CGFloat = {
    let screenHeight = UIScreen.main.bounds.height
    let maxCardHeight = screenHeight * 0.55 / 1.22
    let factorByHeight = (maxCardHeight - 70) / (207 * explorePhotoExtra)
    return min(1.3, max(1.0, factorByHeight))
}()
/// La foto, además, más alta que el diseño base (+15%, +10%, +10% y +10%). El
/// ancho de la card acompaña en 3:4 (exploreCardWidth) para no deformarla.
private let explorePhotoExtra: CGFloat = 1.15 * 1.10 * 1.10 * 1.10
/// Aire extra entre el título y el carrusel (misma medida en el esqueleto).
private let exploreTopOffset: CGFloat = 8
/// ×1.3 y luego −10%: la tarjeta completa queda 17% más grande que antes del
/// cambio a 3:4. El ancho acompaña solo, porque sale de este alto.
private let exploreCardBoost: CGFloat = 1.3 * 0.9 * 1.05
/// El alto final de la foto, con un TECHO por pantalla. Sin él, el ×1.3 y los
/// sucesivos aumentos se comían el espacio del botón: con el Home ya sin scroll,
/// "Consultar a buddies" quedaba fuera de la pantalla y no había forma de
/// llegar a él. El techo deja a la tarjeta —ya escalada al centro (×1.22)— en
/// el 62% del alto de la pantalla, contando su banda de texto de 70.
/// Alto de foto QUE CABE en el espacio real de la pantalla. El Home ya no se
/// desplaza: lo que no entra, no se alcanza. En vez de adivinar con un
/// porcentaje del alto del dispositivo, la Home mide el espacio que le queda al
/// composer y lo publica por el entorno; acá se descuenta el resto de la ficha
/// (la banda de 70), el escalado de la central (×1.22) y el aire vertical.
private struct ExploreCardPhotoKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

/// El ancho que publica quien coloca la tarjeta. En la Home es el visor
/// entero; en el resto de pantallas nadie lo publica y manda el 3:4.
private struct ExploreCardWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var exploreCardWidthOverride: CGFloat? {
        get { self[ExploreCardWidthKey.self] }
        set { self[ExploreCardWidthKey.self] = newValue }
    }
}

/// La Home la enciende: su pantalla no se desplaza, así que el carrusel toma
/// el espacio que sobra y su tarjeta se calcula de ahí. Otras pantallas que
/// usan este composer siguen con el alto fijo de siempre.
private struct ExploreFitsScreenKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var exploreFitsScreen: Bool {
        get { self[ExploreFitsScreenKey.self] }
        set { self[ExploreFitsScreenKey.self] = newValue }
    }
}

extension EnvironmentValues {
    var exploreCardPhotoHeightOverride: CGFloat? {
        get { self[ExploreCardPhotoKey.self] }
        set { self[ExploreCardPhotoKey.self] = newValue }
    }
}

/// El alto DESEADO de la foto. Es solo un tope superior: en la Home el alto
/// real sale del espacio que el layout le deja a la fila (ver exploreCarousel).
/// Ya no lleva ningún techo calculado sobre el alto del dispositivo — ese era
/// un parche del bug de la barra de tabs, que ahora ocupa su espacio de verdad.
private let exploreCardPhotoHeight: CGFloat =
    207 * explorePhotoExtra * exploreSizeFactor * exploreCardBoost

/// El papel de la ficha. Va acá y no inline porque el degradado tiene que
/// terminar EXACTAMENTE en este color: si se separan, aparece una costura entre
/// la foto y la banda. canvas y no surface — es el fondo de la app, así la foto
/// se disuelve en la pantalla en vez de contra un blanco que no existe en
/// ningún otro lado del Home.
private let exploreCardPaper: Color = .canvas

private struct ExploreCarouselCard: View {
    /// Mismo alto resuelto que usa el carrusel: la foto de la ficha y la del
    /// fondo tienen que medir lo mismo o la tarjeta se descuadra.
    @Environment(\.exploreCardPhotoHeightOverride) private var exploreCardPhotoOverride: CGFloat?
    /// El alto que publica quien coloca la tarjeta manda, sin techo: con la
    /// ficha fuera, la foto ocupa TODO el visor, y ese alto es mayor que el
    /// del diseño base. El tope de diseño solo aplica si nadie publica alto.
    private var exploreCardPhoto: CGFloat {
        exploreCardPhotoOverride ?? exploreCardPhotoHeight
    }
    @Environment(\.exploreCardWidthOverride) private var exploreCardAnchoOverride: CGFloat?
    private var exploreCardAncho: CGFloat {
        exploreCardAnchoOverride ?? exploreCardPhoto * 3 / 4
    }

    let photo: ExplorePhoto
    /// Solo el lugar más cercano puede decir "Estás aquí". El encanto y
    /// Cafetería Rosal están a unos 40 m entre sí: con el radio aplicado a
    /// cada card por separado, las dos lo decían a la vez.
    var isNearest: Bool = false
    /// Abre las fotos de Google Maps del lugar. nil = sin botón (tarjeta no activa).
    var onGoogleFotos: (() -> Void)? = nil
    /// Observado para que la distancia cambie mientras caminas. Con la
    /// referencia estática la card solo se repintaba cuando el carrusel se
    /// reordenaba, así que los números se quedaban quietos.
    @EnvironmentObject private var locationService: LocationService
    /// Pulso breve al cambiar la distancia: el número se mueve solo mientras
    /// caminas, y sin una señal el cambio pasa desapercibido.
    @State private var pulsando = false
    /// Distancia MOSTRADA. Solo cambia si el nuevo valor se aleja lo bastante
    /// (DistanceResolver.shouldUpdate); así el ruido no hace saltar el número.
    @State private var shownDistance: Double?
    /// Con histéresis: se enciende a 30 m y se apaga pasados 45 m.
    @State private var isHere = false
    /// Pellizcar para ver de cerca: la gente lo intenta por instinto al ver una
    /// foto. Vuelve sola a su tamaño al soltar (como en Instagram), así que no
    /// hay un estado "con zoom" que el usuario tenga que deshacer.
    @GestureState(resetTransaction: Transaction(animation: .spring(response: 0.35, dampingFraction: 0.8)))
    private var zoom: CGFloat = 1
    @State private var zoomAnchor: UnitPoint = .center
    private var place: APIPlaceCard { photo.place }

    /// Quien recomienda el lugar, no cuánta gente lo conoce: la recomendación
    /// de una persona concreta pesa más como prueba social que un conteo, y
    /// encadena con el subtítulo ("Lugares que recomiendan los buddies de
    /// Lima"). El nombre va en negrita para que se lea antes que el prefijo.
    /// "Estás aquí", "120 m", "3,1 km". La lógica vive en DistanceResolver;
    /// la card solo guarda lo que está mostrando.
    private var etiquetaDistancia: String? {
        guard let d = shownDistance else { return nil }
        // Cerca, el tiempo caminando; lejos, los kilómetros (ver walkLabel).
        // El prefijo "Distancia" solo tiene sentido cuando lo que se muestra
        // ES una distancia: "Distancia A ~5 min caminando" no se puede leer.
        if isHere { return "Estás aquí" }
        let etiqueta = DistanceResolver.walkLabel(d)
        return d < 2000 ? etiqueta : "Distancia \(etiqueta)"
    }

    /// Lo que VoiceOver lee: lo mismo que se ve, en el orden en que se mira.
    private var etiquetaAccesible: String {
        var partes = [place.name]
        if let category = place.category, !category.isEmpty { partes.append(category.capitalized) }
        if photo.esGoogle { partes.append("Sugerido por Google Maps") }
        else if let author = authorFirstName { partes.append("Recomendado por \(author)") }
        else { partes.append("Recomendado por la comunidad") }
        if let d = etiquetaDistancia { partes.append(d) }
        return partes.joined(separator: ", ")
    }

    private func recompute() {
        let nueva = DistanceResolver.distance(from: locationService.stableLocation, to: place)
            ?? place.distanceMeters.map(Double.init)
        if let nueva, DistanceResolver.shouldUpdate(shown: shownDistance, new: nueva) {
            shownDistance = nueva
        }
        isHere = DistanceResolver.isHere(wasHere: isHere, distance: shownDistance, isNearest: isNearest)
    }

    private var authorFirstName: String? {
        guard let full = photo.authorName?.trimmingCharacters(in: .whitespaces),
              !full.isEmpty else { return nil }
        return full.components(separatedBy: " ").first ?? full
    }

    var body: some View {
        // La foto ES la tarjeta: los datos van encima, sobre un degradado, en
        // vez de robarle una banda de 70pt. Un ZStack para que el degradado y
        // el texto se apoyen en el borde inferior de la imagen.
        ZStack(alignment: .bottomLeading) {
            Group {
                if photo.esGoogle {
                    // Google: SOLO memoria (sin ImageCache, que escribe a disco).
                    GoogleMemoryImage(imagePath: photo.url, llenar: true)
                } else {
                    CachedImage(urlString: photo.url) { img in
                        img.resizable().scaledToFill()
                    } placeholder: {
                        Rectangle().fill(Color.sandLight)
                    }
                }
            }
            .scaleEffect(zoom, anchor: zoomAnchor)
            // Ancho EXPLÍCITO (la misma proporción 3:4 que usa el carrusel) y
            // no maxWidth: .infinity. Cuando el scroll del carrusel tiene eje
            // vertical, la pasada de tamaño ideal propone "sin ancho": ahí
            // .infinity se resolvía al ancho intrínseco de la foto —enorme— y
            // la imagen se dibujaba fuera de la tarjeta, a pantalla completa.
            .frame(width: exploreCardAncho, height: exploreCardPhoto)
            .clipped()
            .contentShape(Rectangle())
            // Simultáneo: el pellizco (dos dedos) no bloquea el deslizamiento
            // del carrusel (un dedo). El zoom se queda dentro de la foto.
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        zoomAnchor = value.startAnchor
                        if !CarouselZoomState.shared.isZooming {
                            CarouselZoomState.shared.isZooming = true
                        }
                    }
                    .updating($zoom) { value, state, _ in
                        state = min(max(value.magnification, 1), 4)
                    }
                    .onEnded { _ in CarouselZoomState.shared.isZooming = false }
            )
            // Distancia sobre la foto y no en la ficha: la ficha tiene sus 70pt
            // repartidos al punto, y en la esquina de la imagen un chip con
            // material se lee sobre cualquier fondo. "Estás aquí" va en color
            // de marca porque es la única señal que cambia lo que el viajero
            // puede hacer — está en la puerta.
            .overlay(alignment: .topLeading) {
                if let etiqueta = etiquetaDistancia {
                    // Solo texto, sin icono: la etiqueta ya dice lo que es.
                    Text(etiqueta)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        // Los dígitos ruedan en vez de reemplazarse de golpe.
                        .contentTransition(.numericText())
                        .animation(.snappy(duration: 0.25), value: etiqueta)
                    .foregroundStyle(isHere ? Color.white : Color.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background {
                        if isHere {
                            Capsule().fill(Color.brand)
                        } else {
                            Capsule().fill(.ultraThinMaterial)
                        }
                    }
                    // Zoom leve y vuelta: se nota el cambio sin distraer de la foto.
                    .scaleEffect(pulsando ? 1.15 : 1, anchor: .topLeading)
                    .animation(.spring(response: 0.25, dampingFraction: 0.55), value: pulsando)
                    .padding(6)
                }
            }
            .onAppear { recompute() }
            .onChange(of: locationService.stableLocation) { _, _ in recompute() }
            .onChange(of: isNearest) { _, _ in recompute() }
            // La página es la identidad del ForEach (un entero), así que al
            // rehacerse la secuencia la MISMA vista pasa a mostrar otro lugar y
            // se quedaba con la distancia del anterior: un sitio a 3,5 km
            // seguía diciendo "Estás aquí". Con el lugar cambia el cálculo.
            .onChange(of: photo.id) { _, _ in
                shownDistance = nil
                isHere = false
                recompute()
            }
            .onChange(of: etiquetaDistancia) { viejo, nuevo in
                // Solo cuando el valor cambia de verdad, no en la primera pintura.
                guard viejo != nil, nuevo != nil, viejo != nuevo else { return }
                dlog("📏 [distancia] \(place.name): \(viejo ?? "-") → \(nuevo ?? "-")")
                pulsando = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { pulsando = false }
            }

            // Degradado propio y no material: tiene que oscurecer lo justo para
            // que el texto se lea sobre cualquier foto y desaparecer antes de
            // la mitad. Empieza transparente para no ensuciar la imagen.
            LinearGradient(
                colors: [Color.black.opacity(0), Color.black.opacity(0.62)],
                startPoint: .center,
                endPoint: .bottom,
            )
            .allowsHitTesting(false)

            // Dos líneas y no tres: el nombre manda, y categoría y quién
            // recomienda comparten la segunda separadas por un punto medio.
            // Alineado a la izquierda —como el resto de la app— para que no se
            // lea como el pie de una publicación de red social.
            VStack(alignment: .leading, spacing: 2) {
                Text(place.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                if let g = photo.google {
                    // Descubrimiento: categoría y crédito del autor de la foto. La
                    // marca de Google va en el logo, arriba a la derecha.
                    Text(GoogleDiscoverSupport.segundaLinea(
                        categoria: g.category?.capitalized,
                        autores: g.photos.first?.authors.map(\.name) ?? []))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                } else {
                HStack(spacing: 5) {
                    if let category = place.category, !category.isEmpty {
                        Text(category.capitalized)
                            .font(.system(size: 12.5))
                        Text("·")
                            .font(.system(size: 12.5))
                    }

                    if let author = photo.authorName {
                        Group {
                            if let urlStr = photo.authorAvatarUrl, let url = URL(string: urlStr) {
                                AsyncImage(url: url) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: { Color.sandLight }
                            } else {
                                Circle().fill(Color.sandLight)
                                    .overlay(Text(String(author.prefix(1)))
                                        .font(.system(size: 7, weight: .bold))
                                        .foregroundStyle(Color.ink))
                            }
                        }
                        .frame(width: 16, height: 16)
                        .clipShape(Circle())
                    }

                    if let author = authorFirstName {
                        Text("Recomendado por ")
                            .font(.system(size: 12.5))
                        + Text(author)
                            .font(.system(size: 12.5, weight: .semibold))
                    } else {
                        Text("Recomendado por la comunidad")
                            .font(.system(size: 12.5))
                    }
                }
                // Blanco apagado: la segunda línea acompaña al nombre, no
                // compite con él, y sigue legible sobre el degradado.
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .allowsHitTesting(false)

            // Solo si el lugar está vinculado a Google Maps y el servidor tiene la
            // función encendida. Es un botón aparte: no toca el orden del feed ni
            // las fotos de la comunidad, y no pide nada a Google hasta que se toca.
            // Marca de Google obligatoria al mostrar sus datos fuera de un mapa de
            // Google: logo OFICIAL con contorno (para fondos de foto), sin tocar.
            // Espacio libre ≥ 10 pt a la derecha y arriba.
            if photo.esGoogle {
                GoogleMapsLogo(variante: .sobreFoto)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 10)
                    .padding(.trailing, 10)
                    .allowsHitTesting(false)
            }

            if place.googlePhotosAvailable == true, let abrir = onGoogleFotos {
                GoogleMapsPhotosChip(action: abrir)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Sin esquinas redondeadas ni borde: la foto llega a los bordes y es
        // ella la que delimita la tarjeta.
        .clipped()
        // Para VoiceOver la tarjeta es UNA cosa: el nombre, qué tipo de lugar
        // es, quién lo recomienda y a qué distancia. Sin esto se leía como una
        // imagen sin descripción y tres textos sueltos sobre ella.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(etiquetaAccesible)
        // Sin "desliza hacia arriba": con VoiceOver activo ese gesto es de la
        // propia navegación del sistema, así que la instrucción confundiría.
        // Pasar de recomendación se ofrece como ACCIÓN del rotor.
        .accessibilityAction(named: "Fotos de Google Maps") {
            if place.googlePhotosAvailable == true { onGoogleFotos?() }
        }
    }
}
