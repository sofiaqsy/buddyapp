import SwiftUI
import UIKit

// MARK: – COLOR TOKENS
// Single source of truth. All views consume ONLY these tokens — never hardcoded hex.
//
// Buddy: Villa Rica palette (Forest & Terracotta, approved 18-19 Nov 2026).
// Deep Forest #2F4A3E is the brand: primary buttons, active states, titles.
// Screens stay mostly white; terracotta #C87950 only for shapes, never small text.
// Full rules: .claude/skills/villarica-ux-ui.

extension Color {
    // ── Rediseño de interfaz (Keyla, 1 Dic 2026) ───────────────────
    // Paleta del diseño «Buddy — Rediseño de interfaz». Proporción por pantalla:
    // 60 % hueso y blanco, 30 % verde Buddy, 10 % terracota (solo donde hay que mirar).
    // Los nombres de siempre (canvas, ink, brand…) apuntan a estos valores, así
    // todas las pantallas cambian juntas.
    // Color base nuevo #1F4A42 en toda la app (Keyla, 13 Dic 2026; antes #1F3A2E).
    static let verde950      = Color(hex: "112A25")   // texto sobre salvia, sombras
    static let verde900      = Color(hex: "1F4A42")   // base: encabezado, botones, texto
    static let verde700      = Color(hex: "2F6B60")   // presionado, superficies oscuras
    static let verde500      = Color(hex: "4E8277")   // enlaces, íconos secundarios
    static let verde300      = Color(hex: "A9C1B2")   // texto sobre verde oscuro
    static let salvia100     = Color(hex: "E1E8DC")   // píldora activa, «Ver todos»
    static let salvia50      = Color(hex: "EEF2EA")   // fondo de íconos, chips
    static let hueso         = Color(hex: "F4F3EE")   // fondo de la app
    static let arena         = Color(hex: "EDE9DD")   // mapa, fondos secundarios
    // Tableros del rediseño (1 Dic 2026): Comunidad, Conexiones, Yo.
    static let lienzo        = Color(hex: "F2F1EC")   // fondo de las pantallas rediseñadas
    static let lineaSuave    = Color(hex: "EFEEE8")   // separador dentro de tarjetas blancas
    static let pista         = Color(hex: "E6E4DC")   // fondo de pestañas y etiqueta de día
    static let pildora       = Color(hex: "E9E8E1")   // «Ver todos», contadores en píldora
    static let bordeChip     = Color(hex: "D8D6CD")   // borde de chips de preguntas
    static let terracota600  = Color(hex: "A9532E")   // texto de acento, presionado
    static let terracota300  = Color(hex: "E08A62")   // acento sobre verde
    static let terracota50   = Color(hex: "F8EBE3")   // fondo de ofertas, avisos
    static let success       = Color(hex: "2F7A4F")   // abierto ahora, confirmado

    // ── Backgrounds ────────────────────────────────────────────────
    static let canvas        = Color(hex: "F4F3EE")   // App background — soft white
    static let surface       = Color(hex: "FFFFFF")   // Cards — pure white
    static let surfaceRaised = Color(hex: "EEF2EA")   // Secondary bg / grouped rows
    static let groupedBg     = Color(hex: "EDE9DD")   // Sections, pickers, photo placeholders

    // ── Text ────────────────────────────────────────────────────────
    static let ink           = Color(hex: "1F4A42")   // Primary text — charcoal (not pure black)
    static let inkMuted      = Color(hex: "55655C")   // Secondary text (4.5:1+ on canvas)
    static let inkFaint      = Color(hex: "6B7A71")   // Placeholders / hints
    static let inkInverse    = Color(hex: "FFFFFF")   // Text on dark (CTAs)

    // ── Brand ───────────────────────────────────────────────────────
    /// Deep Forest — primary brand. CTAs, icons, active states, links.
    static let brand         = Color(hex: "1F4A42")
    /// Pressed / hover state.
    static let brandHover    = Color(hex: "2F6B60")
    /// Darkest forest — dark backgrounds, deepest text.
    static let brandDeep     = Color(hex: "112A25")
    /// Disabled state.
    static let brandDisabled = Color(hex: "C9CEC5")

    // Legacy aliases so existing call-sites compile without renaming.
    // teal → brand,  tealDeep → brandDeep gradient anchor,  sand → brand,  sandLight → groupedBg
    static let teal          = Color.brand
    static let tealDeep      = Color(hex: "112A25")   // dark end of brand gradient
    static let sand          = Color.brand
    static let sandLight     = Color.paleSage   // tintes suaves: pale sage (Villa Rica)

    // ── Accent ──────────────────────────────────────────────────────
    /// Soft sage — only for: available, success, location, buddy online.
    /// Never use for CTAs.
    static let accent        = Color(hex: "4E8277")
    /// Legacy alias
    static let onlineGreen   = Color.success

    // ── Semantic ────────────────────────────────────────────────────
    static let warningAmber  = Color(hex: "B8862F")
    static let errorRed      = Color(hex: "C23B32")

    // ── Borders / Lines ─────────────────────────────────────────────
    static let border        = Color(hex: "DCE3D8")
    static let hairline      = Color(hex: "E6E9E2")

    // ── Tab Bar ─────────────────────────────────────────────────────
    static let tabBarBg      = Color(hex: "FFFFFF")
    static let tabBarInactive = Color(hex: "55655C")

    // ── Villa Rica accents ──────────────────────────────────────────
    /// Burnt terracotta — shapes only (active marks, selected pin, dots).
    /// Never small text: 3.0:1 on white.
    static let terracotta    = Color(hex: "C4683F")
    static let sage          = Color(hex: "A8B69B")
    /// Paleta aprobada (Keyla, 19 Nov 2026): Forest + Warm Ivory + Sage +
    /// Coffee Beige; terracota solo como acento ocasional.
    /// paleSage guarda el BEIGE café: círculos/cuadros de categoría e icono.
    static let paleSage      = Color(hex: "E1E8DC")   // sage suave (Keyla eligió la versión verde, 19 Nov 2026)
    static let sandWarm      = Color(hex: "EFE6DA")
    /// Sage suave: pestaña activa y acciones secundarias (texto forest encima).
    static let sageTint      = Color(hex: "E1E8DC")

    // ── Init ────────────────────────────────────────────────────────
    init(hex: String) {
        let h = hex.trimmingCharacters(in: .alphanumerics.inverted)
        var n: UInt64 = 0
        Scanner(string: h).scanHexInt64(&n)
        self.init(
            red:   Double((n >> 16) & 0xFF) / 255,
            green: Double((n >>  8) & 0xFF) / 255,
            blue:  Double( n        & 0xFF) / 255
        )
    }
}

// MARK: – TYPOGRAPHY

enum BT {
    static let displayXL     = Font.system(.largeTitle).weight(.bold)
    static let displayHero   = Font.system(.title).weight(.bold)
    static let displayLarge  = Font.system(.title).weight(.bold)
    static let title1        = Font.system(.title).weight(.bold)
    static let displayMedium = Font.system(.title3).weight(.bold)
    static let title2        = Font.system(.title3).weight(.bold)
    static let title3        = Font.system(.title3).weight(.bold)
    static let subhead       = Font.system(.subheadline)
    static let headline      = Font.system(.callout).weight(.semibold)
    static let body          = Font.system(.callout)
    static let callout       = Font.system(.callout)
    static let footnote      = Font.system(.callout)
    static let footnoteBold  = Font.system(.callout).weight(.semibold)
    static let caption1      = Font.system(.caption)
    static let caption2      = Font.system(.caption)
    static let eyebrow       = Font.system(.caption).weight(.semibold)
}

// MARK: – SPACING & RADIUS

enum Spacing {
    static let xs:   CGFloat =  4
    static let sm:   CGFloat =  8
    static let md:   CGFloat = 16
    static let lg:   CGFloat = 24
    static let xl:   CGFloat = 36
    static let xxl:  CGFloat = 52
    static let edge: CGFloat = 20
}

enum Radius {
    static let sm:  CGFloat = 14
    static let md:  CGFloat = 16
    static let lg:  CGFloat = 20
    static let xl:  CGFloat = 24
}

// MARK: – SHADOWS
// Reduced, warm — opacity 0.06, radius 10, y 4

extension View {
    func cardShadow() -> some View {
        self.shadow(color: .black.opacity(0.06), radius: 10, x: 0, y: 4)
    }
    func liftShadow() -> some View {
        self.shadow(color: .black.opacity(0.08), radius: 16, x: 0, y: 6)
    }
    func mapControlShadow() -> some View {
        self.shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 2)
    }
}

// MARK: – LIQUID GLASS HELPERS

private struct GlassRoundedModifier: ViewModifier {
    let cornerRadius: CGFloat
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }
}

private struct GlassCircleModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content.background(.regularMaterial, in: Circle())
        }
    }
}

private struct GlassPanelModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .glassEffect(.clear, in: Rectangle())
                .overlay(alignment: .top) {
                    Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 0.5)
                }
        } else {
            content
                .background(.ultraThinMaterial)
                .overlay(alignment: .top) {
                    Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 0.5)
                }
        }
    }
}

private struct GlassTabBarModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular, in: Rectangle())
        } else {
            content
                .background(Color.tabBarBg)
                .overlay(alignment: .top) { Divider().opacity(0.4) }
        }
    }
}

extension View {
    func glassCircle() -> some View { modifier(GlassCircleModifier()) }
    func glassRounded(_ radius: CGFloat = Radius.sm) -> some View { modifier(GlassRoundedModifier(cornerRadius: radius)) }
    func glassPanel() -> some View { modifier(GlassPanelModifier()) }
    func glassTabBar() -> some View { modifier(GlassTabBarModifier()) }
}

// MARK: – BUTTON STYLE

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableButtonStyle {
    static var pressable: PressableButtonStyle { PressableButtonStyle() }
}

// MARK: – HAPTICS

enum Haptic {
    static func light()   { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func medium()  { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func heavy()   { UIImpactFeedbackGenerator(style: .heavy).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func error()   { UINotificationFeedbackGenerator().notificationOccurred(.error) }
    static func select()  { UISelectionFeedbackGenerator().selectionChanged() }
}

// MARK: – BRAND GRADIENTS
// Warm earth-tone gradients. Use instead of teal/blue/green gradients.


// MARK: – SECTION TITLE (Villa Rica, 19 Nov 2026)
/// Encabezado de sección como en Inicio: oración (no MAYÚSCULAS), title3 bold
/// y el número en una pastilla pale sage. Recibe el texto tal cual o en
/// mayúsculas y lo pasa a oración.
struct SectionTitle: View {
    let title: String
    var count: Int? = nil

    private var sentence: String {
        let t = title.lowercased()
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(sentence)
                .font(.system(.title3).weight(.bold))
                .foregroundStyle(Color.brand)
                .accessibilityAddTraits(.isHeader)
            if let count, count > 0 {
                Text("\(count)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.brand)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.paleSage, in: Capsule())
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Letra que crece con el tamaño de texto del sistema (Dynamic Type)
// Mismos puntos que `.font(.system(size:weight:))` con el tamaño de texto normal
// (UIFontMetrics no cambia nada en «Grande», el valor por defecto) y crece con
// los tamaños mayores, con tope en xxxLarge para que el diseño no se rompa.
private struct BuddyScaledFont: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    @Environment(\.dynamicTypeSize) private var dts

    private static func style(for size: CGFloat) -> UIFont.TextStyle {
        switch size {
        case ..<12.5: return .caption1
        case ..<13.5: return .footnote
        case ..<15.5: return .subheadline
        case ..<17.5: return .body
        case ..<20.5: return .title3
        case ..<24.5: return .title2
        case ..<30.5: return .title1
        default: return .largeTitle
        }
    }

    static func category(_ d: DynamicTypeSize) -> UIContentSizeCategory {
        switch min(d, .xxxLarge) {
        case .xSmall: return .extraSmall
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        case .xLarge: return .extraLarge
        case .xxLarge: return .extraExtraLarge
        default: return .extraExtraExtraLarge
        }
    }

    /// Keyla, 2 Dic 2026: siempre el tamaño del diseño, aunque el teléfono tenga el texto
    /// más grande («Keep design size always»). Para volver a crecer con el sistema, pon
    /// `followsSystemSize = true`.
    static let followsSystemSize = false

    func body(content: Content) -> some View {
        guard Self.followsSystemSize else { return content.font(.system(size: size, weight: weight)) }
        let category = Self.category(dts)
        let scaled = category == .large ? size
            : UIFontMetrics(forTextStyle: Self.style(for: size))
                .scaledValue(for: size, compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
        return content.font(.system(size: scaled, weight: weight))
    }
}

extension View {
    /// Como `.font(.system(size:weight:))`, pero sigue el tamaño de texto del sistema (tope xxxLarge).
    func buddyFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        modifier(BuddyScaledFont(size: size, weight: weight))
    }
}

// MARK: – Campos de precio y tamaño

/// Precio y tamaño solo aceptan números (Keyla, 2 Dic 2026: el campo dejaba
/// escribir letras). Coma o punto decimal, uno solo, guardado como punto.
enum DecimalInput {
    static func clean(_ s: String) -> String {
        var out = ""
        var sawDot = false
        for ch in s {
            if ch.isASCII && ch.isNumber { out.append(ch) }
            else if (ch == "." || ch == ","), !sawDot { sawDot = true; out.append(".") }
        }
        return out
    }
}

extension View {
    /// Teclado decimal + filtro: lo que no sea número no entra, ni pegado.
    func decimalInput(_ text: Binding<String>) -> some View {
        keyboardType(.decimalPad)
            .onChange(of: text.wrappedValue) { _, v in
                let c = DecimalInput.clean(v)
                if c != v { text.wrappedValue = c }
            }
    }
}
