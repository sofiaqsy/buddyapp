import SwiftUI

// MARK: - Pines, chips y etiquetas del rediseño (Keyla, 1 Dic 2026)
// Del diseño «Buddy — Rediseño de interfaz», tablero «Pines de mapa y chips».
// Un solo componente por pieza; todas las pantallas los usan.

/// Gota del pin (retícula 48 × 56 del diseño). La punta queda abajo al centro.
struct DropShape: Shape {
    func path(in r: CGRect) -> Path {
        let sx = r.width / 48, sy = r.height / 56
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * sx, y: r.minY + y * sy) }
        var path = Path()
        path.move(to: p(24, 54))
        path.addCurve(to: p(42, 24), control1: p(24, 54), control2: p(42, 38.5))
        path.addArc(center: p(24, 24), radius: 18 * sx, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: true)
        path.addCurve(to: p(24, 54), control1: p(6, 38.5), control2: p(24, 54))
        path.closeSubpath()
        return path
    }
}

/// Pin de mapa de Buddy: gota verde Buddy, ícono en blanco y semilla terracota.
/// Seleccionado: gota terracota, más grande y con su nombre encima.
/// Va con `anchor: .bottom` en `BuddyMapPin` (la punta marca el lugar).
struct BuddyDropPin: View {
    /// SF Symbol resuelto de la categoría; si tiene dibujo propio se usa ese.
    let symbol: String
    var selected = false
    var label: String? = nil
    /// Mostrar el nombre aunque no esté seleccionado (p. ej. al elegir dónde recomendar).
    var alwaysShowsLabel = false

    private var width: CGFloat { selected ? 54 : 40 }

    var body: some View {
        VStack(spacing: 6) {
            if let label, !label.isEmpty, selected || alwaysShowsLabel {
                Text(label)
                    .font(.system(size: selected ? 13 : 11, weight: .semibold))
                    .foregroundStyle(Color.verde900)
                    .lineLimit(1)
                    .padding(.horizontal, selected ? 12 : 8)
                    .padding(.vertical, selected ? 7 : 4)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: selected ? 12 : 9))
                    .shadow(color: Color.verde900.opacity(0.14), radius: 7, y: 3)
                    .frame(maxWidth: 170)
                    .fixedSize()
            }
            ZStack(alignment: .top) {
                DropShape()
                    .fill(selected ? Color.terracotta : Color.verde900)
                    .shadow(color: Color.verde950.opacity(0.25), radius: 3, y: 2)
                glyph.padding(.top, width * 0.25)
            }
            .frame(width: width, height: width * 56 / 48)
        }
        .animation(.spring(response: 0.3), value: selected)
    }

    @ViewBuilder private var glyph: some View {
        if let icon = CategoryIcon.buddyIcon(forSymbol: symbol) {
            BuddyIcon(name: icon, size: width * 0.5, color: .white,
                      seedColor: selected ? .verde900 : .terracota300, duotone: false)
        } else {
            Image(systemName: symbol)
                .font(.system(size: width * 0.36, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: width * 0.5, height: width * 0.5)
        }
    }
}

/// Chip de filtro: blanco con borde; activo, verde oscuro con ícono blanco.
struct FilterChip: View {
    let title: String
    /// Categoría para el ícono (el de Buddy si existe). nil = sin ícono.
    var category: String? = nil
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let category {
                    CategoryGlyph(category: category, size: 18, color: selected ? .white : .verde900,
                                  seedColor: selected ? .terracota300 : .terracotta, duotone: !selected)
                }
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(selected ? Color.white : Color.verde900)
            .padding(.leading, category == nil ? 16 : 12)
            .padding(.trailing, 16)
            .frame(minHeight: 40)
            .background(selected ? Color.verde900 : Color.white, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Color.verde900 : Color.border, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Etiqueta de distancia sobre la foto de una tarjeta ("796 m").
struct DistanceTag: View {
    let text: String
    /// Variante oscura (verde Buddy con texto blanco) para destacar.
    var dark = false

    var body: some View {
        HStack(spacing: 4) {
            BuddyIcon(name: .distancia, size: 14, color: dark ? .white : .verde900, duotone: false)
            Text(text).font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(dark ? Color.white : Color.verde900)
        .padding(.leading, 7).padding(.trailing, 10)
        .frame(height: 26)
        .background(dark ? Color.verde900 : Color.white, in: Capsule())
        .shadow(color: Color.verde900.opacity(dark ? 0 : 0.12), radius: 4, y: 1)
    }
}

/// Categoría bajo el título de una tarjeta: ícono y nombre en gris (texto secundario).
struct CategoryTag: View {
    let category: String
    var size: CGFloat = 16

    var body: some View {
        HStack(spacing: 6) {
            CategoryGlyph(category: category, size: size, color: .inkMuted)
            Text(category)
                .font(BT.caption1)
                .foregroundStyle(Color.inkMuted)
                .lineLimit(1)
        }
    }
}
