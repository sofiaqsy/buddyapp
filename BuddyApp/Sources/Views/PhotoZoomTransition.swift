import SwiftUI

// Transición de foto "como Facebook" (Keyla, 21 Nov 2026): la foto crece
// desde su miniatura y, al cerrar (botón o deslizar hacia abajo siguiendo el
// dedo), vuelve encogiéndose a su lugar mientras el fondo negro se desvanece.
// En iOS 18+ es la transición nativa de Apple (.zoom), que ya trae el gesto
// interactivo, el regreso a la miniatura y respeta Reducir movimiento.
// En iOS 17 no hay transición nativa: el visor usa su propio arrastre
// (la foto sigue al dedo, se achica y el fondo se aclara) y un cierre suave.
extension View {
    /// En la miniatura que abre el visor.
    /// Ahora también guarda su marco: el visor vuela desde aquí y vuelve aquí
    /// (la misma transición en toda la app, Keyla, 3 Dic 2026).
    /// Sigue marcando la fuente nativa (.zoom) para los visores de trips que la usan.
    @ViewBuilder
    func photoZoomSource<ID: Hashable>(id: ID, in namespace: Namespace.ID, cornerRadius: CGFloat = 0) -> some View {
        let recorded = photoFrame(PhotoFrames.key(id, namespace), in: .shared, cornerRadius: cornerRadius)
        if #available(iOS 18.0, *) {
            recorded.matchedTransitionSource(id: id, in: namespace)
        } else {
            recorded
        }
    }

    /// En el visor (dentro del fullScreenCover).
    @ViewBuilder
    func photoZoomDestination<ID: Hashable>(id: ID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            self.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            self
        }
    }
}

/// true cuando el sistema maneja abrir/cerrar con zoom (iOS 18+ y con miniatura).
enum PhotoZoom {
    static var systemAvailable: Bool {
        if #available(iOS 18.0, *) { return true } else { return false }
    }
}

/// Física del arrastre para cerrar (iOS 17, o sin miniatura de origen).
/// Probada en PhotoDismissPhysicsTests.
enum PhotoDismissPhysics {
    static let distance: CGFloat = 130        // pt hacia abajo para cerrar
    static let velocity: CGFloat = 1000       // pt/s hacia abajo para cerrar
    static let minScale: CGFloat = 0.75

    /// Escala de la foto mientras se arrastra hacia abajo.
    static func scale(forDrag dy: CGFloat) -> CGFloat { max(minScale, 1 - max(dy, 0) / 1200) }
    /// Opacidad del fondo negro mientras se arrastra.
    static func backdrop(forDrag dy: CGFloat) -> Double { Double(max(0, 1 - abs(dy) / 450)) }
    /// ¿Se cierra al soltar? Por distancia o por un deslizar rápido.
    static func shouldDismiss(dy: CGFloat, predictedDy: CGFloat) -> Bool {
        dy > distance || (dy > 30 && (predictedDy - dy) * 4 > velocity)
    }
}

/// Fuente de zoom solo si hay namespace (las celdas se usan también sin visor).
struct OptionalZoomSource<ID: Hashable>: ViewModifier {
    let id: ID
    let namespace: Namespace.ID?
    func body(content: Content) -> some View {
        if let namespace { content.photoZoomSource(id: id, in: namespace) } else { content }
    }
}

/// Dónde está, en pantalla, la foto que abre el visor y cómo se dibuja ahí.
struct PhotoSource {
    let key: String
    /// Marco del contenedor en coordenadas de pantalla.
    let frame: CGRect
    let cornerRadius: CGFloat
    /// true: la foto se ve entera dentro del marco (scaledToFit); false: lo llena recortada.
    let fit: Bool
    let store: PhotoFrames

    /// Rectángulo que ocupa la imagen dibujada, para una proporción dada (ancho/alto).
    func imageRect(aspect: CGFloat) -> CGRect {
        guard fit, aspect > 0 else { return frame }
        return PhotoGeometry.fit(aspect: aspect, in: frame)
    }
}

enum PhotoGeometry {
    /// Rectángulo centrado con la proporción dada que cabe entero en `box`.
    static func fit(aspect: CGFloat, in box: CGRect) -> CGRect {
        guard aspect > 0, box.width > 0, box.height > 0 else { return box }
        var w = box.width, h = w / aspect
        if h > box.height { h = box.height; w = h * aspect }
        return CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
    }
}

/// Marcos en pantalla de las fotos que abren el visor. Solo `hidden` se observa:
/// la foto original se oculta mientras su copia está en el visor o volando,
/// así nunca se ven dos (Keyla, 3 Dic 2026).
@Observable final class PhotoFrames {
    /// Para las miniaturas marcadas con photoZoomSource (namespace + id).
    static let shared = PhotoFrames()
    static func key<ID: Hashable>(_ id: ID, _ namespace: Namespace.ID) -> String { "\(namespace)|\(id)" }
    @ObservationIgnored var frames: [String: CGRect] = [:]
    @ObservationIgnored var styles: [String: (radius: CGFloat, fit: Bool)] = [:]
    var hidden: String?

    /// Solo si la foto se ve en pantalla; si no, el visor se cierra desvaneciéndose.
    func source(_ key: String) -> PhotoSource? {
        guard let f = frames[key], f.width > 1, f.intersects(UIScreen.main.bounds) else { return nil }
        let st = styles[key] ?? (0, false)
        return PhotoSource(key: key, frame: f, cornerRadius: st.radius, fit: st.fit, store: self)
    }
}

private struct PhotoFrameRecorder: ViewModifier {
    let key: String
    let store: PhotoFrames
    let cornerRadius: CGFloat
    let fit: Bool
    func body(content: Content) -> some View {
        content
            .opacity(store.hidden == key ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                store.frames[key] = $0
                store.styles[key] = (cornerRadius, fit)
            }
    }
}

extension View {
    /// Guarda dónde está esta foto en pantalla para que el visor crezca desde ella y vuelva a ella.
    func photoFrame(_ key: String, in store: PhotoFrames, cornerRadius: CGFloat = 0, fit: Bool = false) -> some View {
        modifier(PhotoFrameRecorder(key: key, store: store, cornerRadius: cornerRadius, fit: fit))
    }
}

/// Abre o cierra el visor sin la animación de la hoja: la foto hace su propio vuelo.
@MainActor func presentPhotoViewer(_ change: () -> Void) {
    var t = Transaction(); t.disablesAnimations = true
    withTransaction(t, change)
}

// MARK: - Vuelo compartido (Keyla, 3 Dic 2026)
// Una sola copia de la foto ya cargada viaja entre su lugar y el visor.
// La usan PlacePhotoViewer (lugares, negocios, productos) y StoryViewerSheet (Comunidad).

extension PhotoGeometry {
    /// Dónde queda la foto entera en el visor (scaledToFit a pantalla completa).
    static func viewerRect(_ img: UIImage) -> CGRect {
        fit(aspect: img.size.width / max(img.size.height, 1), in: UIScreen.main.bounds)
    }
    /// Dónde se ve la foto en el visor con el arrastre y el achique del dedo
    /// (scaleEffect alrededor del centro de la pantalla, luego el desplazamiento).
    static func draggedRect(_ img: UIImage, drag: CGSize, scale k: CGFloat) -> CGRect {
        let r = viewerRect(img), screen = UIScreen.main.bounds
        let cx = screen.midX + (r.midX - screen.midX) * k + drag.width * k
        let cy = screen.midY + (r.midY - screen.midY) * k + drag.height * k
        return CGRect(x: cx - r.width * k / 2, y: cy - r.height * k / 2, width: r.width * k, height: r.height * k)
    }
    static func aspect(_ img: UIImage) -> CGFloat { img.size.width / max(img.size.height, 1) }
}

enum PhotoFlight {
    static let open = Animation.spring(response: 0.36, dampingFraction: 0.86)
    static let close = Animation.spring(response: 0.32, dampingFraction: 0.92)
}

/// La foto que vuela: cambia de marco, radio y recorte a la vez, sin recargarse.
/// Copia de los botones fijos de la página de origen (volver, guardar, compartir):
/// el visor la dibuja encima de la foto que vuela y aparece mientras aterriza (Keyla, 3 Dic 2026).
struct PhotoLandingChrome: View {
    let chrome: AnyView?
    let visibility: Double
    var body: some View {
        if let chrome {
            chrome.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .opacity(visibility).allowsHitTesting(false)
        }
    }
}

struct PhotoFlightLayer: View {
    let image: UIImage
    let rect: CGRect
    let radius: CGFloat
    var body: some View {
        Image(uiImage: image)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: rect.width, height: rect.height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .position(x: rect.midX, y: rect.midY)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

/// Fondo de la foto entera en las fichas (Keyla, 4 Dic 2026, «relleno desenfocado»):
/// la misma foto, agrandada y desenfocada, llena el espacio que la foto entera deja libre.
struct BlurredPhotoFill: View {
    let url: String
    var body: some View {
        Color(red: 0xED/255, green: 0xED/255, blue: 0xEA/255)
            .overlay(CachedImage(urlString: url) { img in img.resizable().scaledToFill() } placeholder: { Color.clear }
                .blur(radius: 26, opaque: true))
            .overlay(Color.black.opacity(0.12))
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
