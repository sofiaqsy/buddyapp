import SwiftUI

// MARK: - BuddyIcon: los íconos propios de Buddy (Keyla, 1 Dic 2026)
//
// Del diseño «Buddy — Rediseño de interfaz» (Iconografía v2): retícula de 24 px,
// trazo firme de 2 px, duotono (relleno verde al 16 %) y una «semilla» terracota
// que marca el lugar en cada ícono de categoría. Los íconos de interfaz nunca la
// llevan. Cada ícono son hasta tres capas en Assets.xcassets/BuddyIcons:
// bi.<nombre>.line (trazo), .fill (relleno) y .seed (semilla), y aquí se apilan
// con los colores de la marca. Un solo componente para toda la app.

enum BuddyIconName: String, CaseIterable {
    // Categorías de lugares (duotono + semilla)
    case miradores, naturaleza, fincas, tostadurias, productos, transporte
    case cataratas, cafeterias, hospedaje, restaurantes, artesania, eventos
    // Interfaz (solo trazo)
    case buscar, distancia, comoLlegar, miUbicacion, atras, mas, guardar, compartir
    case fotos, filtros, horario, llamar, consultar, resenas, listo, cerrar
    // Barra inferior (contorno inactivo; relleno el activo)
    case explorar, explorarActivo, comunidad, comunidadActivo
    case conexiones, conexionesActivo, yo, yoActivo

    var isCategory: Bool {
        switch self {
        case .miradores, .naturaleza, .fincas, .tostadurias, .productos, .transporte,
             .cataratas, .cafeterias, .hospedaje, .restaurantes, .artesania, .eventos: return true
        default: return false
        }
    }
    fileprivate var hasFill: Bool { isCategory || [.explorarActivo, .comunidadActivo, .conexionesActivo, .yoActivo].contains(self) }
    fileprivate var hasSeed: Bool { isCategory || self == .explorarActivo }
    /// Relleno de categoría al 16 % (duotono); el de la barra activa, sólido.
    fileprivate var fillOpacity: Double { isCategory ? 0.16 : 1 }
}

struct BuddyIcon: View {
    let name: BuddyIconName
    /// Tamaño del ícono en puntos (el diseño usa 16, 20, 24, 32 y 48).
    var size: CGFloat = 24
    /// Color del trazo y del relleno. Verde Buddy por defecto; blanco sobre fotos o verde oscuro.
    var color: Color = .verde900
    /// Color de la semilla: terracota; sobre verde oscuro, terracota 300.
    var seedColor: Color = .terracotta
    /// false = sin el relleno al 16 % (íconos blancos sobre un pin o un chip activo).
    var duotone: Bool = true

    var body: some View {
        ZStack {
            if name.hasFill && (duotone || !name.isCategory) { layer("fill").foregroundStyle(color.opacity(name.fillOpacity)) }
            layer("line").foregroundStyle(color)
            if name.hasSeed { layer("seed").foregroundStyle(seedColor) }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)   // decorativo: el botón o la fila lleva la etiqueta
    }

    private func layer(_ kind: String) -> some View {
        Image(decorative: "bi.\(name.rawValue).\(kind)")
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
    }
}

/// Ícono de una categoría de lugar: el propio de Buddy cuando existe, si no el
/// SF Symbol de siempre (actividades, recreación, plaza y cultura aún no tienen dibujo).
struct CategoryGlyph: View {
    let category: String
    var size: CGFloat = 20
    var color: Color = .verde900
    var seedColor: Color = .terracotta
    var duotone: Bool = true

    var body: some View {
        if let icon = CategoryIcon.buddyIcon(for: category) {
            BuddyIcon(name: icon, size: size, color: color, seedColor: seedColor, duotone: duotone)
        } else {
            Image(systemName: CategoryIcon.symbol(for: category))
                .font(.system(size: size * 0.8, weight: .regular))
                .foregroundStyle(color)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

/// Ícono de un pin o tarjeta a partir de un nombre de SF Symbol ya resuelto
/// (p. ej. `RecommendationPin.glyph`): si es uno de categoría, usa el de Buddy.
struct GlyphIcon: View {
    let symbol: String
    var size: CGFloat = 20
    var color: Color = .verde900

    var body: some View {
        if let icon = CategoryIcon.buddyIcon(forSymbol: symbol) {
            BuddyIcon(name: icon, size: size, color: color)
        } else {
            Image(systemName: symbol)
                .font(.system(size: size * 0.8, weight: .regular))
                .foregroundStyle(color)
                .frame(width: size, height: size)
        }
    }
}
