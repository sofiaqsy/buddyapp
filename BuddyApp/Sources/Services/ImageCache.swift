import SwiftUI
import Combine
import ImageIO

// MARK: – Image Cache (memory + disk)

final class ImageCache {
    static let shared = ImageCache()

    private let memory = NSCache<NSString, UIImage>()
    private let diskURL: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("buddy_images", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private init() {
        memory.totalCostLimit = 150 * 1024 * 1024  // 150 MB de bitmaps decodificados (antes 80 MB contaba bytes JPEG)
        memory.countLimit = 120
        trimDisk()
    }

    /// Lado mayor al decodificar (Keyla, 29 Nov 2026, auditoría): alcanza para el
    /// visor a pantalla completa y evita decodificar fotos gigantes.
    static let maxPixelSize = 2048
    /// Disco acotado: al pasar de 200 MB se borran las más viejas hasta 150 MB.
    static let diskLimitBytes = 200 * 1024 * 1024
    static let diskTargetBytes = 150 * 1024 * 1024

    /// Decodifica YA (no al primer dibujo en el main) y reduce si es enorme.
    static func decode(_ data: Data) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return UIImage(data: data) }
        return UIImage(cgImage: cg)
    }

    /// Costo real en memoria: el bitmap decodificado, no los bytes JPEG.
    static func cost(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return Int(image.size.width * image.size.height * image.scale * image.scale * 4) }
        return cg.bytesPerRow * cg.height
    }

    private func trimDisk() {
        let dir = diskURL
        Task.detached(priority: .background) {
            let fm = FileManager.default
            let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
            var items = files.compactMap { f -> (URL, Int, Date)? in
                guard let v = try? f.resourceValues(forKeys: Set(keys)) else { return nil }
                return (f, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
            }
            var total = items.reduce(0) { $0 + $1.1 }
            guard total > ImageCache.diskLimitBytes else { return }
            items.sort { $0.2 < $1.2 }   // las más viejas primero
            for (f, size, _) in items where total > ImageCache.diskTargetBytes {
                try? fm.removeItem(at: f)
                total -= size
            }
            dlog("🧹 [ImageCache] disco recortado a \(total / 1_048_576) MB")
        }
    }

    /// Solo memoria, sin disco: barato para leer en el main al crear la vista.
    func memoryImage(_ url: URL) -> UIImage? {
        memory.object(forKey: cacheKey(url) as NSString)
    }

    func get(_ url: URL) -> UIImage? {
        let key = cacheKey(url)
        if let img = memory.object(forKey: key as NSString) {
            ImageCache.logOrigin("memoria", url)
            return img
        }
        let file = diskURL.appendingPathComponent(key)
        if let data = try? Data(contentsOf: file), let img = Self.decode(data) {
            memory.setObject(img, forKey: key as NSString, cost: Self.cost(img))
            ImageCache.logOrigin("disco", url)
            return img
        }
        ImageCache.logOrigin("red", url)
        return nil
    }

    /// Solo fotos de memoir: son las únicas con ruta reciclada (page_N.jpg), y
    /// el resto del feed inundaría la consola.
    static func logOrigin(_ origin: String, _ url: URL) {
        guard url.absoluteString.contains("memoir-photos") else { return }
        dlog("🖼️ [ImageCache] \(origin) ← \(shortLog(url))")
    }

    static func shortLog(_ url: URL) -> String {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        return c.path.split(separator: "/").suffix(2).joined(separator: "/") + (c.query.map { "?\($0)" } ?? " «sin ?v=»")
    }

    func set(_ image: UIImage, for url: URL) {
        let key = cacheKey(url)
        // Memoria: NSCache es thread-safe, se puede escribir desde cualquier hilo
        memory.setObject(image, forKey: key as NSString, cost: Self.cost(image))
        // Disco: el JPEG se codifica y escribe fuera del hilo que llama (antes se
        // codificaba aquí, a veces en el main).
        let file = diskURL.appendingPathComponent(key)
        Task.detached(priority: .utility) {
            guard let data = image.jpegData(compressionQuality: 0.85) else { return }
            try? data.write(to: file, options: .atomic)
        }
    }

    /// Saca UNA imagen de memoria y disco.
    ///
    /// Puntual y no un vaciado completo: cuando se borra una foto se conoce su
    /// URL exacta, así que no hay razón para tirar las del resto del Home y del
    /// perfil y volver a bajarlas. NSCache no se puede recorrer, pero sí se le
    /// puede pedir una clave concreta.
    func remove(_ url: URL) {
        let key = cacheKey(url)
        dlog("🧹 [ImageCache] remove \(ImageCache.shortLog(url))")
        memory.removeObject(forKey: key as NSString)
        let file = diskURL.appendingPathComponent(key)
        Task(priority: .utility) { try? FileManager.default.removeItem(at: file) }
    }

    /// Descargas en curso por URL. Sin esto, la misma foto pedida a la vez por el
    /// carrusel, las historias y el prefetch se bajaba una vez por cada uno.
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let inFlightLock = NSLock()

    func load(_ url: URL) async -> UIImage? {
        if let cached = get(url) { return cached }
        let key = cacheKey(url)

        inFlightLock.lock()
        if let enCurso = inFlight[key] {
            inFlightLock.unlock()
            return await enCurso.value
        }
        let tarea = Task<UIImage?, Never>(priority: .userInitiated) { [weak self] in
            let data: Data
            do {
                let (d, r) = try await URLSession.shared.data(from: url)
                data = d
                if (r as? HTTPURLResponse)?.statusCode == 404 { Telemetry.track(.photoFailed(Telemetry.photoContext(url), .not_found)); return nil }
            } catch {
                if Telemetry.failure(error) != nil { Telemetry.track(.photoFailed(Telemetry.photoContext(url), .network)) }
                return nil
            }
            guard let image = ImageCache.decode(data) else {
                Telemetry.track(.photoFailed(Telemetry.photoContext(url), .decode)); return nil
            }
            // Se guardan los bytes descargados tal cual: ya son JPEG. Antes se
            // volvía a codificar cada foto (jpegData), CPU de más por imagen.
            self?.store(image, data: data, key: key)
            return image
        }
        inFlight[key] = tarea
        inFlightLock.unlock()

        let image = await tarea.value
        inFlightLock.lock(); inFlight[key] = nil; inFlightLock.unlock()
        return image
    }

    private func store(_ image: UIImage, data: Data, key: String) {
        memory.setObject(image, forKey: key as NSString, cost: Self.cost(image))
        let file = diskURL.appendingPathComponent(key)
        Task(priority: .utility) {
            try? data.write(to: file, options: .atomic)
        }
    }

    private func cacheKey(_ url: URL) -> String {
        url.absoluteString
            .data(using: .utf8)
            .map { $0.base64EncodedString() }?
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
            ?? url.lastPathComponent
    }
}

// MARK: – Shimmer Effect

struct ShimmerEffect: ViewModifier {
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay(
                GeometryReader { geo in
                    let width = geo.size.width * 2.5
                    LinearGradient(
                        colors: [
                            .clear,
                            .white.opacity(0.18),
                            .white.opacity(0.32),
                            .white.opacity(0.18),
                            .clear
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: width)
                    .offset(x: phase * (geo.size.width + width) - width / 2)
                    .blendMode(.plusLighter)
                }
                .clipped()
            )
            // Usar .animation(value:) en lugar de withAnimation en onAppear
            // para que la animación repeatForever no se filtre a la jerarquía padre
            .animation(
                .linear(duration: 1.4).repeatForever(autoreverses: false),
                value: phase
            )
            .onAppear { phase = 1 }
    }
}

extension View {
    func shimmer() -> some View {
        modifier(ShimmerEffect())
    }
}

// MARK: – Skeleton pulse animation

struct SkeletonPulseModifier: ViewModifier {
    @State private var pulsing = false

    func body(content: Content) -> some View {
        content
            .opacity(pulsing ? 0.45 : 1.0)
            .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulsing)
            .onAppear { pulsing = true }
    }
}

extension View {
    func skeletonPulse() -> some View {
        modifier(SkeletonPulseModifier())
    }
}

// MARK: – Skeleton placeholder shapes

struct SkeletonBox: View {
    var cornerRadius: CGFloat = 0
    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(Color.groupedBg)
            .shimmer()
            // El brillo también se recorta: pintaba esquinas cuadradas en círculos y filtros (17 Dic 2026).
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }
}

// MARK: – CachedImage View

struct CachedImage<Content: View, Placeholder: View>: View {
    let url: URL?
    let content: (Image) -> Content
    let placeholder: () -> Placeholder

    @State private var uiImage: UIImage? = nil
    @State private var isLoading = false

    init(
        url: URL?,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.content = content
        self.placeholder = placeholder
        // Si ya está en memoria, se dibuja en el primer cuadro (Keyla, 23 Nov 2026:
        // al deslizar el panel las fotos pasaban por blanco un instante).
        _uiImage = State(initialValue: url.flatMap { ImageCache.shared.memoryImage($0) })
    }

    var body: some View {
        Group {
            if let img = uiImage {
                content(Image(uiImage: img))
                    .transition(.opacity.animation(.easeIn(duration: 0.2)))
            } else {
                ZStack {
                    placeholder()
                    // Show shimmer only while actively loading from network
                    if isLoading {
                        Color.black.opacity(0.001) // transparent touch absorber
                            .shimmer()
                    }
                }
            }
        }
        // Sin guard de "ya tengo imagen": si la URL cambia (p. ej. de cover
        // del destino → portada real cargada async), hay que recargar.
        // La imagen anterior queda visible hasta que llega la nueva (sin parpadeo).
        .task(id: url?.absoluteString) {
            await loadImage()
        }
    }

    private func loadImage() async {
        // Sin URL o con URL nueva: nunca dejar la foto de OTRO lugar mientras
        // carga (Keyla, 4 Dic 2026: «Recomiendas» mostraba la foto anterior).
        guard let url else { uiImage = nil; return }
        if uiImage != nil, ImageCache.shared.memoryImage(url) === uiImage { return }
        // Hit de memoria/disco — disco + decodificación SIEMPRE fuera del main;
        // la asignación de @State, en main.
        if let cached = await Task.detached(priority: .userInitiated, operation: {
            ImageCache.shared.get(url)
        }).value {
            await MainActor.run { uiImage = cached }
            return
        }
        // Network load — show shimmer
        await MainActor.run { uiImage = nil; isLoading = true }
        // Una foto recién subida a veces aún no está disponible en el primer pedido:
        // se reintenta 3 veces (1 s, 2 s, 4 s) en vez de quedar vacía (Keyla, 2 Dic 2026).
        var img = await ImageCache.shared.load(url)
        var wait: UInt64 = 1
        while img == nil, wait <= 8, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
            img = await ImageCache.shared.load(url)
            wait *= 2
        }
        await MainActor.run {
            // Si la nueva no cargó, no dejar la foto ANTERIOR en su lugar: era otra
            // foto (Keyla, 4 Dic 2026: la portada de Rosal seguía mostrando la vieja).
            if !Task.isCancelled { uiImage = img }
            isLoading = false
        }
    }
}

// MARK: – Convenience inits

extension CachedImage where Placeholder == Color {
    init(urlString: String?, @ViewBuilder content: @escaping (Image) -> Content) {
        self.init(
            url: urlString.flatMap { URL(string: $0) },
            content: content,
            placeholder: { Color.groupedBg.opacity(0.8) }
        )
    }
}

extension CachedImage {
    init(urlString: String?, @ViewBuilder content: @escaping (Image) -> Content, @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.init(
            url: urlString.flatMap { URL(string: $0) },
            content: content,
            placeholder: placeholder
        )
    }
}

// MARK: – Prefetch helper

enum ImagePrefetcher {
    static func prefetch(_ urls: [String]) {
        Task.detached(priority: .background) {
            await withTaskGroup(of: Void.self) { group in
                for urlStr in urls.prefix(20) {
                    guard let url = URL(string: urlStr) else { continue }
                    group.addTask { _ = await ImageCache.shared.load(url) }
                }
            }
        }
    }
}
