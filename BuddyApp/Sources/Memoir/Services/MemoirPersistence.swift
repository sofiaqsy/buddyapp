import SwiftUI

/// Handles all file-based persistence for trip memoirs.
///
/// Directory layout per journey:
///   Documents/BuddyApp/memoirs/{journeyId}/
///     book.json
///     images/
///     thumbs/
///     backgrounds/
final class MemoirPersistence {

    static let shared = MemoirPersistence()
    private init() {
        setupDefaultBackgroundIfNeeded()
    }

    // MARK: - Per-journey paths

    private func root(for journeyId: String) -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("BuddyApp/memoirs/\(journeyId)")
    }

    private func imagesDir(for journeyId: String) -> URL {
        let dir = root(for: journeyId).appendingPathComponent("images")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func thumbsDir(for journeyId: String) -> URL {
        let dir = root(for: journeyId).appendingPathComponent("thumbs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func bgDir(for journeyId: String) -> URL {
        let dir = root(for: journeyId).appendingPathComponent("backgrounds")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func bookFile(for journeyId: String) -> URL {
        let dir = root(for: journeyId)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("book.json")
    }

    // MARK: - Shared global background strips (same for all trips)

    private var globalBgDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("BuddyApp/memoir_backgrounds")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Save / Load pages

    /// Borrador → trip real (Keyla, 28 Nov 2026): mueve la carpeta del borrador
    /// al id del journey recién creado al publicar.
    func moveAll(from oldId: String, to newId: String) {
        let fm = FileManager.default
        let src = root(for: oldId), dst = root(for: newId)
        guard fm.fileExists(atPath: src.path) else { return }
        try? fm.removeItem(at: dst)
        try? fm.moveItem(at: src, to: dst)
    }

    /// Borra todo lo guardado de un journey (descartar un borrador).
    func deleteAll(journeyId: String) {
        try? FileManager.default.removeItem(at: root(for: journeyId))
    }

    func save(_ pages: [CollagePage], journeyId: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(pages) else { return }
        try? data.write(to: bookFile(for: journeyId), options: .atomic)
    }

    /// Quita una página del libro por su UUID, que es como la identifica el
    /// servidor desde la migración de client_page_id.
    ///
    /// Preferir SIEMPRE esta sobre la variante por índice: el id no cambia al
    /// reordenar ni al filtrarse una página vacía al publicar.
    func removePage(id: UUID, journeyId: String) {
        var pages = load(journeyId: journeyId)
        guard let index = pages.firstIndex(where: { $0.id == id }) else {
            dlog("📓 [removePage] journeyId=\(journeyId) id=\(id) no está en el libro (páginas=\(pages.count))")
            return
        }
        pages.remove(at: index)
        save(pages, journeyId: journeyId)
        dlog("📓 [removePage] journeyId=\(journeyId) id=\(id) → quedan \(pages.count) página(s)")
    }

    /// Variante por posición, SOLO para fotos anteriores a client_page_id.
    ///
    /// Traduce el índice del servidor al del libro porque no son el mismo: al
    /// publicar se filtran las páginas vacías, así que basta una página sin
    /// contenido antes para desfasarlos. Sin esta traducción se borraba la
    /// página equivocada y la siguiente publicación resucitaba la foto.
    func removePublishedPage(at publishedIndex: Int, journeyId: String) {
        var pages = load(journeyId: journeyId)
        let published = pages.indices.filter { MemoirPersistence.isPublishable(pages[$0]) }
        guard published.indices.contains(publishedIndex) else {
            dlog("📓 [removePublishedPage] journeyId=\(journeyId) page_index=\(publishedIndex) fuera de rango (publicables=\(published.count) de \(pages.count))")
            return
        }
        let index = published[publishedIndex]
        pages.remove(at: index)
        save(pages, journeyId: journeyId)
        dlog("📓 [removePublishedPage] journeyId=\(journeyId) page_index=\(publishedIndex) → local[\(index)] → quedan \(pages.count) página(s)")
    }

    /// Qué páginas llegan al servidor. Vive acá para que el mapeo de índices y
    /// el filtro de publicación no puedan divergir.
    static func isPublishable(_ page: CollagePage) -> Bool {
        !page.itemSnapshots.isEmpty || page.backgroundImageFile != nil
    }

    func load(journeyId: String) -> [CollagePage] {
        let url = bookFile(for: journeyId)
        guard let data = try? Data(contentsOf: url) else {
            dlog("📖 [MemoirPersistence.load] journeyId=\(journeyId) — book.json NOT FOUND at \(url.path)")
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pages = (try? decoder.decode([CollagePage].self, from: data)) ?? []
        dlog("📖 [MemoirPersistence.load] journeyId=\(journeyId) — loaded \(pages.count) page(s)")
        for (i, p) in pages.enumerated() {
            dlog("📖 [MemoirPersistence.load]   page[\(i)] id=\(p.id) itemSnapshots=\(p.itemSnapshots.count) bgFile=\(p.backgroundImageFile ?? "nil") thumbFile=\(p.thumbnailFileName ?? "nil")")
        }
        return pages
    }

    // MARK: - CanvasViewModel ↔ CollagePage

    @MainActor
    func snapshot(from vm: CanvasViewModel, existing page: CollagePage, journeyId: String) -> CollagePage {
        var p = page
        p.backgroundRGBA = rgba(of: vm.canvasBackground)
        // Fondo elegido por el usuario: se guarda con la página (antes se perdía).
        if vm.hasPhotoBackground, let bg = vm.backgroundImage,
           let data = bg.jpegData(compressionQuality: 0.85) {
            let name = "\(page.id)_bg.jpg"
            try? data.write(to: bgDir(for: journeyId).appendingPathComponent(name))
            p.backgroundImageFile = name
        }
        p.itemSnapshots = vm.items.map { item in
            let imgFile      = writeImage(item.image,         name: "\(item.id)_img",  journeyId: journeyId, force: true)
            let origFile     = writeImage(item.originalImage, name: "\(item.id)_orig", journeyId: journeyId, force: false)
            let borderedFile = item.cachedBorderedImage.map { writeImage($0, name: "\(item.id)_bordered", journeyId: journeyId, force: true) }
            return CollageItemSnapshot(
                id: item.id,
                imageFile: imgFile,
                originalImageFile: origFile,
                cachedBorderedFile: borderedFile,
                isSticker: item.isSticker,
                x: item.position.x,
                y: item.position.y,
                scale: item.scale,
                rotationRadians: item.rotation.radians,
                zIndex: item.zIndex,
                edgeShape: item.edgeShape,
                borderWidth: item.borderWidth,
                borderRGBA: rgba(of: item.borderColor)
            )
        }
        return p
    }

    @MainActor
    func restoreVM(from page: CollagePage, journeyId: String) -> CanvasViewModel {
        let vm = CanvasViewModel()
        vm.canvasBackground = color(from: page.backgroundRGBA)
        vm.backgroundImage  = page.backgroundImageFile.flatMap { loadBackground($0, journeyId: journeyId) }
        vm.hasPhotoBackground = page.backgroundImageFile.map { !$0.hasPrefix("bg_strip_") } ?? false
        vm.items = buildItems(from: page, journeyId: journeyId)
        return vm
    }

    func buildItems(from page: CollagePage, journeyId: String) -> [CollageItem] {
        page.itemSnapshots.compactMap { snap in
            guard let img  = readImage(snap.imageFile,         journeyId: journeyId),
                  let orig = readImage(snap.originalImageFile, journeyId: journeyId) else { return nil }
            let bordered = snap.cachedBorderedFile.flatMap { readImage($0, journeyId: journeyId) }
            let type: CollageItemType = snap.isSticker ? .sticker(img) : .photo(img)
            var item = CollageItem(
                id: snap.id,
                type: type,
                originalImage: orig,
                position: CGPoint(x: snap.x, y: snap.y),
                scale: snap.scale,
                rotation: Angle(radians: snap.rotationRadians),
                zIndex: snap.zIndex
            )
            item.edgeShape           = snap.edgeShape
            item.borderWidth         = snap.borderWidth
            item.borderColor         = color(from: snap.borderRGBA)
            item.cachedBorderedImage = bordered
            return item
        }
    }

    func backgroundColor(from page: CollagePage) -> Color {
        color(from: page.backgroundRGBA)
    }

    // MARK: - Thumbnails

    @MainActor
    func generateThumbnail(vm: CanvasViewModel, canvasSize: CGSize, pageId: UUID, journeyId: String) -> String? {
        guard canvasSize != .zero else { return nil }

        // Red de seguridad: si la única foto de la página se agregó en el
        // instante en que canvasSize aún era .zero (el VM recién recreado al
        // cambiar de página), addPhoto se salta el layout "a pantalla
        // completa" y la foto queda chica, sin cubrir el canvas. Eso deja el
        // fondo blanco del canvas asomando detrás — franja horizontal que
        // termina horneada dentro del JPEG exportado. Antes de renderizar, se
        // vuelve a aplicar el layout de 1 foto: si ya cubría, no cambia nada;
        // si no cubría, lo corrige acá, en el último punto antes de guardar.
        let fotoCount = vm.sortedItems.reduce(0) { acc, it in
            if case .photo = it.type { return acc + 1 }; return acc
        }
        // Con un fondo propio, la foto suelta es una capa: no se estira.
        if fotoCount == 1, !vm.hasPhotoBackground { vm.applyLayout(.one, in: canvasSize) }

        let bgImage = vm.backgroundImage
        let veil = !vm.hasPhotoBackground

        let renderer = ImageRenderer(content:
            ZStack {
                if let bg = bgImage {
                    Image(uiImage: bg).resizable().scaledToFill()
                    if veil { Color.white.opacity(0.55) }
                } else {
                    vm.canvasBackground
                }
                ForEach(vm.sortedItems) { item in
                    self.thumbItemView(item)
                }
            }
            .frame(width: canvasSize.width, height: canvasSize.height)
            .clipped()
        )
        renderer.scale = 2
        renderer.isOpaque = true   // sin canal alpha: JPEG directo, sin warnings ni memoria extra

        guard let img = renderer.uiImage else { return nil }
        guard let data = img.jpegData(compressionQuality: 0.82) else { return nil }
        let filename = "\(pageId)_thumb.jpg"
        try? data.write(to: thumbsDir(for: journeyId).appendingPathComponent(filename))
        return filename
    }

    /// Una foto = una página, sin editor (Keyla, 25 Nov 2026): se guarda la foto
    /// como miniatura (máx. 1280 px, JPEG 0.82) y sale la página lista para subir.
    func photoPage(_ image: UIImage, journeyId: String) -> CollagePage? {
        let maxSide: CGFloat = 1280
        let s = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * s).rounded(), height: (image.size.height * s).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true
        let img = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let data = img.jpegData(compressionQuality: 0.82) else { return nil }
        var page = CollagePage()
        let filename = "\(page.id)_thumb.jpg"
        do { try data.write(to: thumbsDir(for: journeyId).appendingPathComponent(filename)) } catch { return nil }
        page.thumbnailFileName = filename
        return page
    }

    func loadThumbnail(_ filename: String, journeyId: String) -> UIImage? {
        guard let data = try? Data(contentsOf: thumbsDir(for: journeyId).appendingPathComponent(filename))
        else { return nil }
        return UIImage(data: data)
    }

    // MARK: - Background strips

    func loadBackground(_ filename: String, journeyId: String) -> UIImage? {
        // Try journey-specific first, then global
        let journeyUrl = bgDir(for: journeyId).appendingPathComponent(filename)
        if let data = try? Data(contentsOf: journeyUrl) { return UIImage(data: data) }
        let globalUrl = globalBgDir.appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: globalUrl) else { return nil }
        return UIImage(data: data)
    }

    func backgroundStripExists(_ filename: String) -> Bool {
        FileManager.default.fileExists(atPath: globalBgDir.appendingPathComponent(filename).path)
    }

    private func setupDefaultBackgroundIfNeeded() {
        guard !backgroundStripExists("bg_strip_0.jpg") else { return }
        for ext in ["jpg", "jpeg", "png"] {
            if let url  = Bundle.main.url(forResource: "book_background", withExtension: ext),
               let data = try? Data(contentsOf: url),
               let image = UIImage(data: data) {
                sliceBackground(image, strips: 3)
                return
            }
        }
        if let image = UIImage(named: "book_background") { sliceBackground(image, strips: 3) }
    }

    @discardableResult
    func sliceBackground(_ image: UIImage, strips: Int = 3) -> [String] {
        let src = image.normalized()
        guard let cg = src.cgImage else { return [] }
        let totalW = CGFloat(cg.width)
        let totalH = CGFloat(cg.height)
        let stripW = (totalW / CGFloat(strips)).rounded(.down)
        var filenames: [String] = []
        for i in 0..<strips {
            let rect = CGRect(x: CGFloat(i) * stripW, y: 0, width: stripW, height: totalH)
            guard let cropped = cg.cropping(to: rect) else { continue }
            let strip    = UIImage(cgImage: cropped, scale: 1, orientation: .up)
            let filename = "bg_strip_\(i).jpg"
            try? strip.jpegData(compressionQuality: 0.88)?
                .write(to: globalBgDir.appendingPathComponent(filename))
            filenames.append(filename)
        }
        return filenames
    }

    // MARK: - Image helpers

    @discardableResult
    private func writeImage(_ image: UIImage, name: String, journeyId: String, force: Bool = false) -> String {
        let ext      = image.hasAlpha ? "png" : "jpg"
        let filename = "\(name).\(ext)"
        let url      = imagesDir(for: journeyId).appendingPathComponent(filename)
        if force || !FileManager.default.fileExists(atPath: url.path) {
            let data = image.hasAlpha ? image.pngData() : image.jpegData(compressionQuality: 0.82)
            try? data?.write(to: url)
        }
        return filename
    }

    private func readImage(_ filename: String, journeyId: String) -> UIImage? {
        guard let data = try? Data(contentsOf: imagesDir(for: journeyId).appendingPathComponent(filename))
        else { return nil }
        return UIImage(data: data)
    }

    // MARK: - Color helpers

    func rgba(of color: Color) -> [Double] {
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return [Double(r), Double(g), Double(b), Double(a)]
    }

    func color(from rgba: [Double]) -> Color {
        Color(red: rgba[safe: 0] ?? 1, green: rgba[safe: 1] ?? 1,
              blue: rgba[safe: 2] ?? 1, opacity: rgba[safe: 3] ?? 1)
    }

    // MARK: - Thumbnail item renderer

    @MainActor @ViewBuilder
    func thumbItemView(_ item: CollageItem) -> some View {
        let shape        = thumbClipShape(for: item)
        let scaledBorder = CGFloat(item.borderWidth) * CGFloat(item.scale)
        let img          = item.cachedBorderedImage ?? item.image
        // Misma geometría explícita que el editor: ancho Y alto del aspecto real
        let w = 180 * item.scale
        let h = w * img.size.height / max(img.size.width, 1)
        Image(uiImage: img)
            .resizable()
            .frame(width: w, height: h)
            .clipShape(shape)
            .overlay {
                if item.borderWidth > 0, !item.isSticker {
                    shape.stroke(item.borderColor, lineWidth: scaledBorder)
                }
            }
            .rotationEffect(item.rotation)
            .position(item.position)
    }

    private func thumbClipShape(for item: CollageItem) -> AnyShape {
        guard !item.isSticker else { return AnyShape(Rectangle()) }
        switch item.edgeShape {
        case .none:       return AnyShape(Rectangle())
        case .tornBottom: return AnyShape(TornBottomShape())
        case .tornTop:    return AnyShape(TornTopShape())
        case .tornRight:  return AnyShape(TornRightShape())
        case .tornLeft:   return AnyShape(TornLeftShape())
        case .diagonalTR: return AnyShape(DiagonalTRShape())
        case .diagonalBL: return AnyShape(DiagonalBLShape())
        }
    }
}
