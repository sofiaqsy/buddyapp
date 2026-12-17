import SwiftUI
import PhotosUI
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// "Agregar foto" en toda la app (Keyla, 26 Nov 2026): la cámara se abre sola y,
/// en la misma pantalla, un botón para elegir de la galería. Devuelve JPEG
/// (máx. 1600 px, 0.8), como el resto de las subidas.
struct PhotoCaptureView: View {
    var maxCount: Int = 1
    let onPick: ([Data]) -> Void
    @Environment(\.dismiss) private var dismiss
    /// Si se da, cierra con esto en vez de dismiss (cámara incrustada, Nuevo trip).
    var onClose: (() -> Void)? = nil
    private func close() { if let onClose { onClose() } else { dismiss() } }
    @StateObject private var camera = CameraModel()
    @State private var galleryItems: [PhotosPickerItem] = []
    @State private var loadingGallery = false
    @State private var showGallery = false
    @State private var galleryError = false
    /// Fotos tomadas en esta sesión de cámara (modo varias fotos): la cámara
    /// sigue abierta y se terminan con "Listo" (Keyla, 28 Nov 2026).
    @State private var shots: [CapturedShot] = []
    @State private var flash = false
    @State private var confirmDiscard = false
    @State private var shutterHaptic = UIImpactFeedbackGenerator(style: .medium)
    private var continuous: Bool { maxCount > 1 }
    private var remaining: Int { max(0, maxCount - shots.count) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if camera.state == .running {
                BuddyCameraPreview(session: camera.session).ignoresSafeArea()
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "camera").font(.system(size: 34)).foregroundStyle(.white.opacity(0.8))
                    if camera.state == .starting {
                        Text("Abriendo la cámara…").font(BT.footnote).foregroundStyle(.white.opacity(0.85))
                    } else {
                        // Sin cámara o sin permiso: decirlo claro y dar la salida (Keyla, 2 Dic 2026).
                        Text(camera.state == .denied ? "Permite la cámara en Ajustes" : "Cámara no disponible")
                            .font(BT.footnoteBold).foregroundStyle(.white)
                        Text(camera.state == .denied
                             ? "Buddy necesita permiso para tomar fotos. También puedes elegir una de tu galería."
                             : "Elige una foto de tu galería.")
                            .font(BT.footnote).foregroundStyle(.white.opacity(0.85))
                            .multilineTextAlignment(.center).padding(.horizontal, 40)
                        HStack(spacing: 10) {
                            if camera.state == .denied {
                                Button("Abrir Ajustes") {
                                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                                }
                                .font(BT.footnoteBold).foregroundStyle(.white)
                                .padding(.horizontal, 16).frame(height: 44).background(.white.opacity(0.18), in: Capsule())
                            }
                            Button("Elegir de Galería") { showGallery = true }
                                .font(BT.footnoteBold).foregroundStyle(Color.verde900)
                                .padding(.horizontal, 16).frame(height: 44).background(.white, in: Capsule())
                        }
                        .padding(.top, 4)
                    }
                }
            }

            VStack {
                HStack {
                    Button { if shots.isEmpty { close() } else { confirmDiscard = true } } label: {
                        Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).background(.black.opacity(0.35), in: Circle())
                    }
                    .accessibilityLabel("Cancelar")
                    Spacer()
                    if camera.state == .running {
                        Button { Haptic.select(); camera.flashOn.toggle() } label: {
                            Image(systemName: camera.flashOn ? "bolt.fill" : "bolt.slash")
                                .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 44, height: 44).background(.black.opacity(0.35), in: Circle())
                        }
                        .accessibilityLabel(camera.flashOn ? "Flash encendido" : "Flash apagado")
                    }
                    Spacer()
                    // «Siguiente» con el número de fotos elegidas (antes «Listo»).
                    Button { finish([]) } label: {
                        HStack(spacing: 6) {
                            Text(continuous ? "Siguiente" : "Listo").font(.system(size: 15, weight: .bold))
                            if !shots.isEmpty {
                                Text("\(shots.count)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                                    .frame(minWidth: 22, minHeight: 22).background(Color.verde900, in: Circle())
                            }
                        }
                        .foregroundStyle(Color.verde900)
                        .padding(.horizontal, 18).frame(height: 44).background(.white, in: Capsule())
                    }
                    .disabled(shots.isEmpty)
                    .opacity(shots.isEmpty ? 0.45 : 1)
                    .accessibilityLabel("Siguiente, \(shots.count) fotos")
                }
                .padding(.horizontal, 16).padding(.top, 8)
                Spacer()
                if !shots.isEmpty {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Array(shots.enumerated()), id: \.element.id) { i, shot in
                                    ZStack(alignment: .topTrailing) {
                                        Image(uiImage: shot.thumb).resizable().scaledToFill()
                                            .frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 14))
                                            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white, lineWidth: 2))
                                            .overlay(alignment: .topLeading) {
                                                Text("\(i + 1)").font(.system(size: 11, weight: .heavy)).foregroundStyle(.white)
                                                    .frame(width: 20, height: 20).background(Color.verde900, in: Circle()).padding(4)
                                            }
                                        Button { withAnimation(.snappy(duration: 0.2)) { shots.removeAll { $0.id == shot.id } } } label: {
                                            Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                                .frame(width: 22, height: 22).background(.black.opacity(0.6), in: Circle())
                                        }
                                        .padding(3)
                                        .accessibilityLabel("Quitar foto \(i + 1)")
                                    }
                                    .id(shot.id)
                                    .transition(.scale(scale: 0.4).combined(with: .opacity))
                                }
                                Text("\(shots.count) de \(maxCount) fotos").font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.9)).shadow(color: .black.opacity(0.6), radius: 3)
                                    .padding(.leading, 4)
                            }
                            .padding(.horizontal, 16).padding(.top, 8)
                        }
                        .onChange(of: shots.count) { _, _ in
                            if let last = shots.last { withAnimation(.snappy(duration: 0.2)) { proxy.scrollTo(last.id, anchor: .trailing) } }
                        }
                    }
                    .padding(.bottom, 12)
                }
                HStack {
                    // Galería en la misma pantalla.
                    // Botón propio + photosPicker(isPresented:): responde aunque la pantalla
                    // aún esté apareciendo, y se puede abrir solo (Keyla, 26 Nov 2026).
                    Button { showGallery = true } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "photo.on.rectangle").font(.system(size: 20, weight: .semibold))
                            Text("Galería").font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(.white).frame(width: 72, height: 60)
                        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .accessibilityLabel("Elegir de la galería")
                    Spacer()
                    Button { shoot() } label: {
                        ZStack {
                            Circle().stroke(.white, lineWidth: 4).frame(width: 78, height: 78)
                            Circle().fill(.white).frame(width: 64, height: 64)
                        }
                    }
                    .disabled(camera.state != .running || camera.capturing || remaining == 0)
                    .opacity(camera.state == .running && remaining > 0 ? 1 : 0.4)
                    .accessibilityLabel("Tomar foto")
                    Spacer()
                    Button { camera.flip() } label: {
                        Image(systemName: "arrow.triangle.2.circlepath.camera").font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white).frame(width: 72, height: 60)
                            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .disabled(camera.state != .running)
                    .opacity(camera.state == .running ? 1 : 0.4)
                    .accessibilityLabel("Cambiar de cámara")
                }
                .padding(.horizontal, 24).padding(.bottom, 24)
            }

            // Destello del obturador: respuesta inmediata, sin esperar el procesamiento.
            Color.white.opacity(flash ? 0.55 : 0).ignoresSafeArea().allowsHitTesting(false)

            if loadingGallery {
                ProgressView().tint(.white).controlSize(.large)
            }
        }
        .tracksScreen(.photoCapture)
        .animation(.snappy(duration: 0.2), value: shots.count)
        .confirmationDialog("¿Descartar \(shots.count == 1 ? "la foto" : "las \(shots.count) fotos")?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Descartar", role: .destructive) { shots = []; close() }
            Button("Seguir tomando fotos", role: .cancel) {}
        }
        .photosPicker(isPresented: $showGallery, selection: $galleryItems, maxSelectionCount: max(1, remaining), matching: .images)
        // Sin cámara (o sin permiso), la galería se abre sola.
        .onChange(of: camera.state) { _, st in
            if st == .unavailable || st == .denied { showGallery = true }
        }
        .alert("No pudimos abrir esa foto", isPresented: $galleryError) {
            Button("Elegir otra") { showGallery = true }
            Button("Cerrar", role: .cancel) {}
        } message: { Text("Puede estar guardada en iCloud y no se pudo descargar. Revisa tu conexión y prueba otra vez, o elige otra foto.") }
        .statusBarHidden()
        .task {
            shutterHaptic.prepare()
            camera.onShot = { data, thumb in
                if continuous {
                    shots.append(CapturedShot(data: data, thumb: thumb))
                    if shots.count >= maxCount { finish([]) }
                } else {
                    onPick([data]); close()
                }
            }
            await camera.start()
        }
        .onDisappear { camera.stop() }
        .onChange(of: galleryItems) { _, items in
            guard !items.isEmpty else { return }
            loadingGallery = true
            Task {
                var out: [Data] = []
                for item in items {
                    if let j = await PhotoCaptureView.loadJPEG(item) { out.append(j) }
                }
                loadingGallery = false
                // Vaciar la selección: si una foto falla, volver a elegirla sí cuenta (Keyla, 26 Nov 2026).
                galleryItems = []
                if out.isEmpty { galleryError = true; return }
                if continuous {
                    // La galería se suma a la tira y la cámara sigue abierta (Keyla, 28 Nov 2026):
                    // se pueden juntar fotos tomadas y de la galería; se termina con "Listo".
                    let thumbs = await Task.detached(priority: .userInitiated) {
                        out.map { ImageDownsample.image($0, maxPixel: 240) }
                    }.value
                    for (d, t) in zip(out, thumbs) where shots.count < maxCount {
                        shots.append(CapturedShot(data: d, thumb: t ?? UIImage()))
                    }
                } else {
                    finish(out)
                }
            }
        }
    }

    /// Obturador (Keyla, 28 Nov 2026): vibración y destello AL TOCAR, no cuando
    /// la foto termina de procesarse; la foto se procesa fuera del hilo principal.
    private func shoot() {
        guard camera.state == .running, !camera.capturing, remaining > 0 else { return }
        shutterHaptic.impactOccurred()
        shutterHaptic.prepare()
        flash = true
        withAnimation(.easeOut(duration: 0.18)) { flash = false }
        camera.capture()
    }

    /// Entrega las fotos tomadas (y las de la galería) y cierra.
    private func finish(_ extra: [Data]) {
        let all = shots.map(\.data) + extra
        shots = []
        if !all.isEmpty { onPick(all) }
        close()
    }

    /// Carga una foto de la galería: primero como datos y, si no se puede leer
    /// (algunas fotos HEIC, Live Photos o de iCloud), como archivo de imagen.
    /// La reducción a JPEG corre fuera del hilo principal.
    static func loadJPEG(_ item: PhotosPickerItem) async -> Data? {
        if let d = try? await item.loadTransferable(type: Data.self),
           let j = await Task.detached(priority: .userInitiated, operation: { ImageDownsample.jpeg(d) }).value { return j }
        if let f = try? await item.loadTransferable(type: PickedImageFile.self),
           let d = try? Data(contentsOf: f.url),
           let j = await Task.detached(priority: .userInitiated, operation: { ImageDownsample.jpeg(d) }).value { return j }
        return nil
    }

    /// JPEG de máx. 1600 px a 0.8.
    static func jpeg(_ data: Data) -> Data? {
        if let img = UIImage(data: data) { return jpeg(img) }
        // Respaldo con ImageIO (lee más formatos y ya reduce a 1600 px).
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.8)
    }
    static func jpeg(_ img: UIImage) -> Data? {
        let maxSide: CGFloat = 1600
        let s = min(1, maxSide / max(img.size.width, img.size.height))
        let size = CGSize(width: img.size.width * s, height: img.size.height * s)
        let r = UIGraphicsImageRenderer(size: size).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        return r.jpegData(compressionQuality: 0.8)
    }
}

/// La foto elegida como archivo (respaldo cuando no llega como datos).
struct PickedImageFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + received.file.lastPathComponent)
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.copyItem(at: received.file, to: dst)
            return PickedImageFile(url: dst)
        }
    }
}

extension View {
    /// Presenta la cámara con la galería en la misma pantalla.
    func photoCapture(isPresented: Binding<Bool>, maxCount: Int = 1, onPick: @escaping ([Data]) -> Void) -> some View {
        fullScreenCover(isPresented: isPresented) { PhotoCaptureView(maxCount: maxCount, onPick: onPick) }
    }
}

@MainActor
final class CameraModel: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    enum State { case starting, running, denied, unavailable }
    @Published var state: State = .starting
    /// true solo mientras el sensor toma la foto; el procesamiento no bloquea la siguiente.
    @Published var capturing = false
    /// Flash del disparo (tablero «Crear publicación · Elegir fotos», 1 Dic 2026).
    @Published var flashOn = false
    /// Foto lista: JPEG (máx. 1600 px) y miniatura para la tira.
    var onShot: ((Data, UIImage) -> Void)?
    private let processing = DispatchQueue(label: "buddy.camera.processing", qos: .userInitiated)
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private var position: AVCaptureDevice.Position = .back
    private let queue = DispatchQueue(label: "buddy.camera")

    func start() async {
        #if targetEnvironment(simulator)
        // El simulador no tiene cámara: una cámara de prueba para revisar el flujo
        // (obturador, tira de miniaturas, "Listo"). Nunca llega a un teléfono.
        state = .running; return
        #endif
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { state = .denied; return }
        default: state = .denied; return
        }
        guard configure() else { state = .unavailable; return }
        let s = session
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async { s.startRunning(); c.resume() }
        }
        state = .running
    }

    func stop() {
        let s = session
        queue.async { if s.isRunning { s.stopRunning() } }
    }

    private func configure() -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        session.inputs.forEach { session.removeInput($0) }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return false }
        session.addInput(input)
        if !session.outputs.contains(output) {
            guard session.canAddOutput(output) else { return false }
            session.addOutput(output)
        }
        return true
    }

    func flip() {
        position = position == .back ? .front : .back
        if !configure() { position = position == .back ? .front : .back; _ = configure() }
    }

    func capture() {
        guard !capturing else { return }
        capturing = true
        #if targetEnvironment(simulator)
        let n = Int.random(in: 0...359)
        capturing = false   // como la cámara real: el sensor queda libre antes de procesar
        processing.async {
            let img = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1600)).image { c in
                UIColor(hue: CGFloat(n) / 360, saturation: 0.5, brightness: 0.8, alpha: 1).setFill()
                c.fill(CGRect(x: 0, y: 0, width: 1200, height: 1600))
                ("Foto de prueba \(n)" as NSString).draw(at: CGPoint(x: 80, y: 760), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 90), .foregroundColor: UIColor.white])
            }
            guard let raw = img.jpegData(compressionQuality: 0.9), let jpeg = ImageDownsample.jpeg(raw),
                  let thumb = ImageDownsample.image(raw, maxPixel: 240) else { return }
            Task { @MainActor in self.onShot?(jpeg, thumb) }
        }
        return
        #endif
        let settings = AVCapturePhotoSettings()
        // Prioriza la rapidez del disparo sin bajar del equilibrio estándar.
        settings.photoQualityPrioritization = output.maxPhotoQualityPrioritization == .quality ? .balanced : output.maxPhotoQualityPrioritization
        if flashOn, output.supportedFlashModes.contains(.on) { settings.flashMode = .on }
        output.capturePhoto(with: settings, delegate: self)
    }

    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let raw = photo.fileDataRepresentation()
        // Ya se puede tomar la siguiente: lo que sigue no toca el hilo principal.
        Task { @MainActor in self.capturing = false }
        guard let raw else { return }
        processing.async {
            // Una sola lectura con ImageIO: sin decodificar la foto completa ni redibujarla.
            guard let jpeg = ImageDownsample.jpeg(raw),
                  let thumb = ImageDownsample.image(raw, maxPixel: 240) else { return }
            Task { @MainActor in self.onShot?(jpeg, thumb) }
        }
    }
}

/// Una foto tomada en la sesión de cámara.
struct CapturedShot: Identifiable {
    let id = UUID()
    let data: Data
    let thumb: UIImage
}

/// Reducción de fotos con ImageIO, segura fuera del hilo principal: lee la foto
/// ya reducida (sin decodificarla completa) y la codifica en JPEG 0.8, máx. 1600 px.
enum ImageDownsample {
    static func cgImage(_ data: Data, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel] as CFDictionary)
    }
    static func image(_ data: Data, maxPixel: Int) -> UIImage? {
        cgImage(data, maxPixel: maxPixel).map { UIImage(cgImage: $0) }
    }
    static func jpeg(_ data: Data, maxPixel: Int = 1600, quality: CGFloat = 0.8) -> Data? {
        guard let cg = cgImage(data, maxPixel: maxPixel) else { return nil }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dst) ? out as Data : nil
    }
}

private struct BuddyCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView(); v.layer2.session = session; v.layer2.videoGravity = .resizeAspectFill; return v
    }
    func updateUIView(_ uiView: PreviewView, context: Context) {}
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var layer2: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
