import SwiftUI
import PhotosUI

// MARK: – Container (switches book ↔ editor)

struct TripBookContainerView: View {
    let journey: APIJourney
    @StateObject private var bookVM: TripBookViewModel
    @Environment(\.dismiss) private var dismiss

    init(journey: APIJourney) {
        self.journey = journey
        _bookVM = StateObject(wrappedValue: TripBookViewModel(journeyId: journey.id))
    }

    var body: some View {
        Group {
            if bookVM.isEditing {
                TripCanvasEditorView(vm: bookVM.editingVM, bookVM: bookVM)
                    .id(bookVM.currentPageIndex)
            } else {
                TripBookView(bookVM: bookVM, journey: journey, onDismiss: { dismiss() })
            }
        }
        .animation(.easeInOut(duration: 0.22), value: bookVM.isEditing)
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.hidden, for: .navigationBar)
    }
}

// MARK: – Book view (swipe pages + strip)

struct TripBookView: View {
    @ObservedObject var bookVM: TripBookViewModel
    let journey: APIJourney
    let onDismiss: () -> Void

    @State private var showFinishConfirm = false
    @State private var isFinishing = false
    @State private var tripStatus: String

    init(bookVM: TripBookViewModel, journey: APIJourney, onDismiss: @escaping () -> Void) {
        self.bookVM = bookVM
        self.journey = journey
        self.onDismiss = onDismiss
        _tripStatus = State(initialValue: journey.status ?? "planning")
    }

    private var isActive: Bool { tripStatus == "active" }

    var body: some View {
        ZStack {
            Color(white: 0.93).ignoresSafeArea()

            // Swipeable pages
            TabView(selection: $bookVM.currentPageIndex) {
                ForEach(Array(bookVM.pages.enumerated()), id: \.element.id) { index, page in
                    TripPageDisplayView(page: page, journeyId: journey.id)
                        .tag(index)
                        .onTapGesture { bookVM.enterEdit(at: index) }
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            // Top bar
            VStack {
                HStack(alignment: .center) {
                    // Cerrar
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(.black.opacity(0.45), in: Circle())
                    }

                    Spacer()

                    // Título
                    VStack(spacing: 2) {
                        Text(journey.title ?? journey.destination?.name ?? "trip")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text("Portadas · \(bookVM.pages.count)")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.65))
                    }

                    Spacer()

                    // Acción derecha: publicar (activo) o lápiz (completado)
                    if isActive {
                        Button {
                            Haptic.medium()
                            showFinishConfirm = true
                        } label: {
                            if isFinishing {
                                ProgressView().tint(.white)
                                    .frame(width: 38, height: 38)
                            } else {
                                HStack(spacing: 5) {
                                    Image(systemName: "paperplane.fill")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text("Cerrar")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.ink, in: Capsule())
                            }
                        }
                        .disabled(isFinishing)
                    } else {
                        Button { bookVM.enterEdit(at: bookVM.currentPageIndex) } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .background(Color.teal.opacity(0.85), in: Circle())
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 56)
                Spacer()
            }

            // Bottom strip
            VStack {
                Spacer()
                bottomStrip
            }
        }
        .navigationBarHidden(true)
        .confirmationDialog("¿Cerrar y publicar trip?", isPresented: $showFinishConfirm, titleVisibility: .visible) {
            Button("Cerrar y publicar") { finishTrip() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Tu trip quedará completado y visible para la comunidad.")
        }
    }

    private func finishTrip() {
        isFinishing = true
        let currentPages = bookVM.pages
        let jId = journey.id
        Task {
            try? await APIClient.shared.publishJourney(journeyId: jId, tripId: journey.tripId, pages: currentPages)
            await MainActor.run {
                tripStatus = "completed"
                isFinishing = false
                Haptic.success()
                onDismiss()
            }
        }
    }

    private var bottomStrip: some View {
        VStack(spacing: 0) {
            Text("\(bookVM.currentPageIndex + 1) / \(bookVM.pages.count)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.top, 8)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(bookVM.pages.enumerated()), id: \.element.id) { index, page in
                        TripPageThumbnailCard(
                            page: page,
                            journeyId: journey.id,
                            isSelected: bookVM.currentPageIndex == index
                        ) {
                            withAnimation(.spring(response: 0.3)) { bookVM.currentPageIndex = index }
                        }
                        .contextMenu {
                            Button { bookVM.enterEdit(at: index) } label: {
                                Label("Editar portada", systemImage: "pencil")
                            }
                            if bookVM.pages.count > 1 {
                                Divider()
                                Button(role: .destructive) {
                                    bookVM.deletePage(at: index)
                                } label: {
                                    Label("Eliminar portada", systemImage: "trash")
                                }
                            }
                        }
                    }
                    // Add page
                    Button { bookVM.addPage() } label: {
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(.secondary.opacity(0.4),
                                              style: StrokeStyle(lineWidth: 1.5, dash: [4]))
                                .frame(width: 58, height: 86)
                                .overlay {
                                    Image(systemName: "plus")
                                        .font(.system(size: 20, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                            Text("Nueva")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
            }
        }
        .background(.ultraThinMaterial)
    }
}

// MARK: – Full-page display (read-only)

struct TripPageDisplayView: View {
    let page: CollagePage
    let journeyId: String
    @State private var thumbnail: UIImage? = nil
    @State private var bgImage:   UIImage? = nil

    private let bottomStripHeight: CGFloat = 132

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                if let bg = bgImage {
                    Image(uiImage: bg).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height).clipped()
                    Color.white.opacity(0.55)
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    Color(red: page.backgroundRGBA[safe: 0] ?? 1,
                          green: page.backgroundRGBA[safe: 1] ?? 1,
                          blue:  page.backgroundRGBA[safe: 2] ?? 1)
                }

                if let thumb = thumbnail {
                    Image(uiImage: thumb).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height - bottomStripHeight)
                        .clipped().transition(.opacity)
                } else if page.itemSnapshots.isEmpty {
                    VStack(spacing: 12) {
                        Spacer()
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 48)).foregroundStyle(.secondary)
                        Text("Toca para agregar fotos")
                            .font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(height: geo.size.height - bottomStripHeight)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height).clipped()
        }
        .ignoresSafeArea()
        .onAppear { loadThumbnail(); loadBgImage() }
        .onChange(of: page.editVersion) { _, _ in thumbnail = nil; loadThumbnail() }
        .onChange(of: page.backgroundImageFile) { _, _ in loadBgImage() }
    }

    private func loadThumbnail() {
        guard let filename = page.thumbnailFileName else { return }
        let jId = journeyId
        Task.detached(priority: .userInitiated) {
            let img = MemoirPersistence.shared.loadThumbnail(filename, journeyId: jId)
            await MainActor.run { thumbnail = img }
        }
    }

    private func loadBgImage() {
        guard let filename = page.backgroundImageFile else { bgImage = nil; return }
        let jId = journeyId
        Task.detached(priority: .userInitiated) {
            let img = MemoirPersistence.shared.loadBackground(filename, journeyId: jId)
            await MainActor.run { bgImage = img }
        }
    }
}

// MARK: – Thumbnail card

struct TripPageThumbnailCard: View {
    let page: CollagePage
    let journeyId: String
    let isSelected: Bool
    let onTap: () -> Void
    @State private var thumbnail: UIImage? = nil

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(red: page.backgroundRGBA[safe: 0] ?? 1,
                                    green: page.backgroundRGBA[safe: 1] ?? 1,
                                    blue:  page.backgroundRGBA[safe: 2] ?? 1))
                        .frame(width: 58, height: 86)
                    if let thumb = thumbnail {
                        Image(uiImage: thumb).resizable().scaledToFill()
                            .frame(width: 58, height: 86)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    if isSelected {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.teal, lineWidth: 2.5)
                            .frame(width: 58, height: 86)
                    }
                }
                .shadow(color: .black.opacity(isSelected ? 0.25 : 0.1),
                        radius: isSelected ? 6 : 3, y: 2)
            }
        }
        .buttonStyle(.plain)
        .onAppear { loadThumbnail() }
        .onChange(of: page.editVersion) { _, _ in thumbnail = nil; loadThumbnail() }
    }

    private func loadThumbnail() {
        guard let filename = page.thumbnailFileName else { return }
        let jId = journeyId
        Task.detached(priority: .userInitiated) {
            let img = MemoirPersistence.shared.loadThumbnail(filename, journeyId: jId)
            await MainActor.run { thumbnail = img }
        }
    }
}

// MARK: – Canvas editor (HomeView adapted)

private enum ActivePanel: Equatable { case none, edge, border, layout, crop, stickers }

struct TripCanvasEditorView: View {
    @ObservedObject var vm: CanvasViewModel
    @ObservedObject var bookVM: TripBookViewModel
    /// Cuando el editor se abre para sumar una foto a una recomendación, guardar
    /// no alcanza: la foto tiene que quedar publicada o el lugar no la muestra.
    /// El botón cambia de nombre porque cambia lo que hace — decir "Guardar" y
    /// además publicar sería mentirle al usuario sobre el alcance de su toque.
    var onPublish: (() -> Void)? = nil
    /// Trip en curso (Keyla, 28 Nov 2026): el editor es la pantalla del trip.
    /// "Guardar" deja el borrador y cierra; "Publicar" (con confirmación) publica.
    var onPublishTrip: (() -> Void)? = nil
    /// Abrir la cámara al entrar si la página está vacía.
    var autoOpenCamera = false
    /// Invitado sin identidad: antes de publicar, iniciar sesión (como "Publicar este trip").
    var signInBeforePublish = false
    @State private var showIdentity = false
    /// Borrador: al publicar se elige el lugar y se crea el trip (Keyla, 28 Nov 2026).
    var onPublishDraft: ((APIJourney) -> Void)? = nil
    @State private var showPlacePicker = false
    @State private var publishPreview: [UIImage] = []

    @State private var showPublishConfirm = false
    @State private var showNothingToPublish = false
    @State private var canvasSize: CGSize = .zero
    @State private var photoPickerItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var isImportingPhotos = false
    @State private var showCamera      = false
    /// Qué hacer con las fotos que llegan de la cámara (tablero «Editar página»).
    @State private var addMode: AddMode = .newPages
    /// Hoja «¿Cómo usar esta foto?» (tablero 2a, Keyla 1 Dic 2026).
    @State private var pendingPhotos: PendingPhotos? = nil
    @State private var showTextTool = false
    @State private var textDraft = ""
    @State private var showFreeCrop    = false
    @State private var activePanel: ActivePanel = .none
    /// Crear publicación · 2 (Keyla, 1 Dic 2026): miniaturas y borrar foto.
    @State private var thumbs: [UIImage] = []
    @State private var confirmDeletePage = false

    private let lightHaptic = UIImpactFeedbackGenerator(style: .light)

    // El lienzo mide EXACTAMENTE lo que mide la publicación en el feed —
    // lo que ves al editar es lo que se publica. Única fuente de verdad.
    private var pageSize: CGSize { CanvasViewModel.pageSize }

    var body: some View {
        ZStack {
            Color(white: 0.08).ignoresSafeArea()

            CanvasView(vm: vm, canvasSize: $canvasSize)
                .frame(width: pageSize.width, height: pageSize.height)
                .clipped()
                // Bajo la barra superior, como el tablero (foto en y = 112).
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, 112)
                .onTapGesture { vm.selectedItemId = nil; activePanel = .none }
                .overlay(alignment: .bottomLeading) {
                    if vm.hasPhotoBackground {
                        HStack(spacing: 5) {
                            Image(systemName: "square").font(.system(size: 10, weight: .bold))
                            Text("Fondo").font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(10)
                        .frame(width: pageSize.width, height: pageSize.height, alignment: .bottomLeading)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 112)
                        .allowsHitTesting(false)
                    }
                }
                .overlay {
                    // Lienzo vacío: invitación directa, tap abre la galería
                    if vm.items.isEmpty && !vm.hasPhotoBackground && !vm.isProcessing {
                        // Cámara al instante, con la galería en la misma pantalla (Keyla, 26 Nov 2026).
                        Button { addMode = .newPages; showCamera = true } label: {
                            VStack(spacing: 12) {
                                Image(systemName: "photo.on.rectangle.angled")
                                    .font(.system(size: 34, weight: .light))
                                    .foregroundStyle(Color.teal)
                                Text("Toca para agregar tus fotos")
                                    .font(BT.callout)
                                    .foregroundStyle(Color.inkMuted)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(width: pageSize.width, height: pageSize.height)
                    }
                }

            if vm.isProcessing { processingOverlay }
            if bookVM.isLoadingPage { pageLoadingOverlay("Cargando portada…") }
            // Fotos de la galería (pueden venir de iCloud con señal lenta, Keyla 25 Nov 2026).
            if isImportingPhotos { pageLoadingOverlay("Cargando tus fotos…") }

            // Top bar: volver · «Foto 1 de 2» · quitar esta foto
            VStack {
                HStack(spacing: 12) {
                    Button {
                        activePanel = .none
                        bookVM.exitEdit(canvasSize: canvasSize)
                    } label: {
                        Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).background(.white.opacity(0.12), in: Circle())
                    }
                    .accessibilityLabel("Volver a elegir fotos")
                    Text("Página \(bookVM.currentPageIndex + 1) de \(max(1, bookVM.pages.count))")
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                    // Deshacer (tablero «Editar página»): quitar página vive en la tira.
                    Button { lightHaptic.impactOccurred(); vm.undo(); refreshThumbs() } label: {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white.opacity(vm.canUndo ? 1 : 0.35))
                            .frame(width: 44, height: 44).background(.white.opacity(0.12), in: Circle())
                    }
                    .disabled(!vm.canUndo)
                    .accessibilityLabel("Deshacer")
                }
                .padding(.top, 52).padding(.horizontal, 16)
                Spacer()
            }

            // Right tool column
            HStack {
                Spacer()
                VStack {
                    Spacer()
                    if vm.selectedItemId != nil {
                        rightToolColumn
                            .transition(.asymmetric(
                                insertion: .move(edge: .trailing).combined(with: .opacity),
                                removal:   .move(edge: .trailing).combined(with: .opacity)
                            ))
                    }
                    Spacer()
                }
                .padding(.bottom, 110)
            }
            .padding(.trailing, 12)
            .animation(.spring(response: 0.32, dampingFraction: 0.8), value: vm.selectedItemId)

            // Miniaturas · herramientas · Siguiente (tablero «Crear publicación · 2»)
            VStack(spacing: 12) {
                subPanel
                thumbStrip
                toolBar
                nextButton
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 30)
            .animation(.spring(response: 0.35, dampingFraction: 0.78), value: activePanel)
        }
        .ignoresSafeArea()
        .photosPicker(isPresented: $showPhotoPicker,
                      selection: $photoPickerItems,
                      maxSelectionCount: 10,
                      matching: .images)
        .onChange(of: photoPickerItems) { _, items in
            guard !items.isEmpty else { return }
            isImportingPhotos = true
            Task {
                await loadPhotos(items)
                isImportingPhotos = false
            }
        }
        .task(id: autoOpenCamera) {
            guard autoOpenCamera, vm.items.isEmpty else { return }
            try? await Task.sleep(nanoseconds: 450_000_000)
            if vm.items.isEmpty { addMode = .newPages; showCamera = true }
        }
        .sheet(isPresented: $showIdentity) {
            IdentitySheet(purpose: .publish) {
                if onPublishDraft != nil { showPlacePicker = true } else { showPublishConfirm = true }
            }
        }
        .onChange(of: showPlacePicker) { _, open in
            if open { publishPreview = bookVM.previewPages() }
        }
        // Paso 3 · Detalles y publicar (tablero «CrearPublicar», Keyla 1 Dic 2026).
        .fullScreenCover(isPresented: $showPlacePicker) {
            CrearPublicarView(
                previewPhotos: publishPreview,
                onBack: { showPlacePicker = false },
                onSaveDraft: {
                    showPlacePicker = false
                    bookVM.exitEdit(canvasSize: canvasSize)
                },
                onCreated: { created in
                    showPlacePicker = false
                    bookVM.exitEdit(canvasSize: canvasSize)
                    onPublishDraft?(created)
                })
        }
        .alert("¿Publicar este trip?", isPresented: $showPublishConfirm) {
            Button("Publicar") {
                if onPublishDraft != nil { showPlacePicker = true; return }
                bookVM.exitEdit(canvasSize: canvasSize)
                onPublishTrip?()
            }
            Button("Seguir editando", role: .cancel) {}
        } message: { Text("Tus fotos se verán en tu perfil y en Comunidad.") }
        .alert("Agrega al menos una foto", isPresented: $showNothingToPublish) {
            Button("Agregar fotos") { addMode = .newPages; showCamera = true }
            Button("Cerrar", role: .cancel) {}
        }
        .photoCapture(isPresented: $showCamera, maxCount: 10) { datas in
            // Decodificar y reducir fuera del hilo principal (Keyla, 28 Nov 2026):
            // antes se hacía aquí, en el hilo de la pantalla, foto por foto.
            let mode = addMode
            addMode = .newPages
            let maxPx = CanvasViewModel.maxImagePx
            Task {
                let images = await Task.detached(priority: .userInitiated) {
                    datas.compactMap { UIImage(data: $0)?.limitedToMaxDimension(maxPx) }
                }.value
                guard !images.isEmpty else { return }
                switch mode {
                case .ask:
                    // «Foto»: primero se elige cómo usarla (tablero 2a).
                    pendingPhotos = PendingPhotos(images: images)
                case .background:
                    vm.setBackgroundPhoto(images[0])
                    for img in images.dropFirst() { vm.addPhoto(img, in: .zero) }
                case .newPages:
                    // Una foto por página: la primera va a la página actual si está
                    // vacía; cada otra, a una página nueva.
                    for (i, img) in images.enumerated() {
                        if !(i == 0 && bookVM.editingVM.items.isEmpty && !bookVM.editingVM.hasPhotoBackground) { bookVM.addPage() }
                        bookVM.editingVM.addPhoto(img, in: pageSize)
                    }
                }
                refreshThumbs()
            }
        }
        .fullScreenCover(isPresented: $showFreeCrop) {
            if let sel = vm.selectedItem, !sel.isSticker {
                FreeCropView(
                    image: sel.image,
                    original: sel.originalImage,
                    onCancel: { showFreeCrop = false },
                    onApply: { cropped in
                        vm.setCroppedImage(id: sel.id, image: cropped)
                        showFreeCrop = false
                    }
                )
            }
        }
        .onChange(of: vm.selectedItemId) { _, id in if id == nil { activePanel = .none } }
        .alert("Aviso", isPresented: .constant(vm.errorMessage != nil)) {
            Button("Entendido") { vm.errorMessage = nil }
        } message: { Text(vm.errorMessage ?? "") }
        .sheet(item: $pendingPhotos) { p in
            UsarFotoSheet(images: p.images,
                          pageNumber: bookVM.currentPageIndex + 1,
                          nextPageNumber: bookVM.pages.count + 1) { choice in
                pendingPhotos = nil
                apply(choice, to: p.images)
            }
            .presentationDetents([.height(500)])
            .presentationDragIndicator(.hidden)
            .presentationCornerRadius(28)
        }
        .alert("Texto", isPresented: $showTextTool) {
            TextField("Escribe aquí", text: $textDraft)
            Button("Agregar") {
                let t = textDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty, let img = BuddyTextSticker.render(t.uppercased()) {
                    vm.addStickerImage(img, in: canvasSize)
                }
                textDraft = ""
            }
            Button("Cancelar", role: .cancel) { textDraft = "" }
        } message: { Text("Se agrega como sticker sobre la página.") }
    }

    /// Lo elegido en «¿Cómo usar esta foto?».
    private func apply(_ choice: UsarFotoSheet.Choice, to images: [UIImage]) {
        switch choice {
        case .sticker:
            for img in images {
                vm.addPhoto(img, in: .zero)
                if let id = vm.items.last?.id { Task { await vm.makeSticker(id: id) } }
            }
        case .background:
            vm.setBackgroundPhoto(images[0])
            for img in images.dropFirst() { vm.addFramedPhoto(img, in: canvasSize) }
        case .framed:
            for img in images { vm.addFramedPhoto(img, in: canvasSize) }
        case .newPage:
            for img in images {
                bookVM.addPage()
                bookVM.editingVM.addPhoto(img, in: pageSize)
            }
        }
        refreshThumbs()
    }

    // MARK: Right tool column

    private var rightToolColumn: some View {
        VStack(spacing: 0) {
            if let selected = vm.selectedItem {
                if let id = vm.selectedItemId {
                    IGToolBtn(icon: "plus.square.on.square", label: "Copiar") { vm.duplicateItem(id: id) }
                    IGToolBtn(icon: selected.isSticker ? "photo" : "scissors",
                              label: selected.isSticker ? "Foto" : "Silueta") {
                        activePanel = .none
                        if selected.isSticker { vm.revertToPhoto(id: id) } else { Task { await vm.makeSticker(id: id) } }
                    }
                    if !selected.isSticker {
                        IGToolBtn(icon: "crop", label: "Recortar") { activePanel = .none; showFreeCrop = true }
                        IGToolBtn(icon: "square.dashed", label: "Marco", active: activePanel == .border) {
                            withAnimation { activePanel = activePanel == .border ? .none : .border }
                        }
                        IGToolBtn(icon: "photo.fill", label: "Fondo") {
                            vm.useAsBackground(id: id); activePanel = .none
                        }
                        IGToolBtn(icon: "circle.dashed", label: "Bordes", active: activePanel == .edge) {
                            withAnimation { activePanel = activePanel == .edge ? .none : .edge }
                        }
                    }
                    toolDivider
                    IGToolBtn(icon: "trash", label: "Borrar", tint: .red) {
                        vm.deleteItem(id: id); activePanel = .none
                    }
                }
            }
        }
        .padding(.vertical, 10).padding(.horizontal, 6)
        // Fondo más sólido y claro que el letterbox — la barra no se funde con el negro
        .background(Color(white: 0.16).opacity(0.96), in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }

    private var toolDivider: some View {
        Rectangle().fill(.white.opacity(0.15)).frame(width: 28, height: 0.5).padding(.vertical, 4)
    }

    // MARK: Crear publicación · 2 (tablero «CrearEditor», Keyla 1 Dic 2026)

    private func refreshThumbs() {
        // Miniaturas de cada foto; la actual sale de lo que se está editando.
        DispatchQueue.main.async { thumbs = bookVM.previewPages() }
    }

    private var thumbStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text("PÁGINAS").font(.system(size: 11, weight: .bold)).tracking(1)
                    .foregroundStyle(Color(red: 0.66, green: 0.69, blue: 0.67))
                ForEach(Array(thumbs.enumerated()), id: \.offset) { i, img in
                    let on = i == bookVM.currentPageIndex
                    Button { activePanel = .none; bookVM.goToPage(i) } label: {
                        Image(uiImage: img).resizable().scaledToFill()
                            .frame(width: 42, height: 56).clipShape(RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(on ? .white : .clear, lineWidth: 2))
                            .overlay(alignment: .topLeading) {
                                Text("\(i + 1)").font(.system(size: 10, weight: .heavy))
                                    .foregroundStyle(on ? Color.verde900 : .white)
                                    .frame(width: 16, height: 16)
                                    .background(on ? Color.white : Color.black.opacity(0.6), in: Circle())
                                    .padding(3)
                            }
                            .opacity(on ? 1 : 0.7)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if thumbs.count > 1 || !vm.items.isEmpty {
                            Button(role: .destructive) {
                                bookVM.goToPage(i); confirmDeletePage = true
                            } label: { Label("Quitar página", systemImage: "trash") }
                        }
                    }
                    .accessibilityLabel("Página \(i + 1)\(on ? ", seleccionada" : "")")
                    .accessibilityHint("Mantén presionado para quitarla")
                }
                Button { activePanel = .none; addMode = .newPages; showCamera = true } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus").font(.system(size: 13, weight: .bold))
                        Text("Página").font(.system(size: 12, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(height: 56)
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Agregar una página")
            }
            .padding(.horizontal, 16)
        }
        .frame(height: 56)
        .confirmationDialog("¿Quitar esta página?", isPresented: $confirmDeletePage, titleVisibility: .visible) {
            Button("Quitar página", role: .destructive) {
                activePanel = .none
                if bookVM.pages.count > 1 {
                    bookVM.deletePage(at: bookVM.currentPageIndex)
                    bookVM.enterEdit(at: bookVM.currentPageIndex)   // seguir en el editor
                }
                else { for it in vm.items { vm.deleteItem(id: it.id) } }
                refreshThumbs()
            }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("Se quita de esta publicación. Tus fotos de la galería no cambian.") }
        .onAppear { refreshThumbs() }
        .onChange(of: bookVM.pages.count) { _, _ in refreshThumbs() }
        .onChange(of: bookVM.currentPageIndex) { _, _ in refreshThumbs() }
        .onChange(of: vm.items.count) { _, _ in refreshThumbs() }
        .onChange(of: vm.backgroundImage) { _, _ in refreshThumbs() }
    }

    /// La foto sobre la que actúan las herramientas: la elegida o la primera.
    private func ensureSelection() -> UUID? {
        if let id = vm.selectedItemId { return id }
        let first = vm.items.first(where: { !$0.isSticker })?.id ?? vm.items.first?.id
        vm.selectedItemId = first
        return first
    }

    /// Agregar a esta página (tablero «Editar página»): Fondo · Foto · Stickers · Texto · Collage.
    /// Lo que se hace con UNA capa (silueta, recorte, marco) vive en la columna de la derecha.
    private var toolBar: some View {
        HStack(spacing: 2) {
            toolTab("photo", "Fondo", on: false) {
                activePanel = .none; addMode = .background; showCamera = true
            }
            toolTab("photo.badge.plus", "Foto", on: false) {
                activePanel = .none; addMode = .ask; showCamera = true
            }
            toolTab("face.smiling", "Stickers", on: activePanel == .stickers) {
                withAnimation { activePanel = activePanel == .stickers ? .none : .stickers }
            }
            toolTab("textformat", "Texto", on: false) {
                activePanel = .none; showTextTool = true
            }
            toolTab("rectangle.split.2x2", "Collage", on: activePanel == .layout) {
                guard !vm.items.isEmpty else { return }
                withAnimation { activePanel = activePanel == .layout ? .none : .layout }
            }
        }
        .padding(.horizontal, 8)
    }

    private func toolTab(_ icon: String, _ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button { lightHaptic.impactOccurred(); action() } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 20, weight: .medium))
                Text(label).font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .background(on ? .white.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    /// «Siguiente» → Paso 3 (borrador). En los otros modos hace lo de antes.
    private var nextButton: some View {
        let isTrip = onPublishTrip != nil
        let label = isTrip ? "Siguiente" : ((onPublish == nil) ? "Guardar" : "Publicar")
        return Button {
            activePanel = .none
            if isTrip {
                let hasContent = !vm.items.isEmpty || bookVM.pages.contains(where: MemoirPersistence.isPublishable)
                if !hasContent { showNothingToPublish = true }
                else if signInBeforePublish { showIdentity = true }
                else if onPublishDraft != nil { showPlacePicker = true }
                else { showPublishConfirm = true }
                return
            }
            bookVM.exitEdit(canvasSize: canvasSize)
            onPublish?()
        } label: {
            HStack(spacing: 8) {
                Text(label).font(.system(size: 16, weight: .bold))
                Image(systemName: isTrip ? "arrow.right" : "checkmark").font(.system(size: 16, weight: .bold))
            }
            .foregroundStyle(Color.verde900)
            .frame(maxWidth: .infinity).frame(height: 52)
            .background(.white, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }

    private static let stickerTexts = ["VILLA RICA", "CAFÉ DE ALTURA", "PASCO · PERÚ", "MI TRIP"]

    private var stickerPanel: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Self.stickerTexts + [Self.todayText], id: \.self) { t in
                    Button {
                        lightHaptic.impactOccurred()
                        if let img = BuddyTextSticker.render(t) { vm.addStickerImage(img, in: canvasSize) }
                        activePanel = .none
                    } label: {
                        BuddyTextSticker(text: t).scaleEffect(0.8)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Sticker \(t)")
                }
            }
            .padding(.horizontal, 16)
        }
        .frame(height: 76)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 12)
    }

    private static var todayText: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "es_PE"); f.dateFormat = "d MMM yyyy"
        return f.string(from: Date()).uppercased()
    }

    // MARK: Sub panels

    @ViewBuilder
    private var subPanel: some View {
        switch activePanel {
        case .edge:   edgePanel.transition(.move(edge: .bottom).combined(with: .opacity))
        case .border: borderPanel.transition(.move(edge: .bottom).combined(with: .opacity))
        case .layout: layoutPanel.transition(.move(edge: .bottom).combined(with: .opacity))
        case .stickers: stickerPanel.transition(.move(edge: .bottom).combined(with: .opacity))
        case .crop:   EmptyView()
        case .none:   EmptyView()
        }
    }

    // MARK: Layout panel — plantillas rápidas para acomodar las fotos

    private var layoutPanel: some View {
        HStack(spacing: 10) {
            layoutOption(.one,        label: "1 foto")
            layoutOption(.twoColumns, label: "2 vert.")
            layoutOption(.twoRows,    label: "2 horiz.")
            layoutOption(.grid4,      label: "4 fotos")
        }
        .padding(.horizontal, 16)
        .frame(height: 76)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
        .padding(.horizontal, 12)
    }

    @ViewBuilder
    private func layoutOption(_ layout: CanvasViewModel.CanvasLayout, label: String) -> some View {
        Button {
            vm.applyLayout(layout, in: pageSize)
            lightHaptic.impactOccurred()
            withAnimation { activePanel = .none }
        } label: {
            VStack(spacing: 5) {
                LayoutPreview(layout: layout)
                    .frame(width: 34, height: 30)
                Text(label).font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .frame(width: 60, height: 60)
            .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private var edgePanel: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(PhotoEdgeShape.allCases, id: \.self) { shape in
                    let isActive = vm.selectedItem?.edgeShape == shape
                    Button {
                        if let id = vm.selectedItemId { vm.setEdgeShape(shape, for: id); lightHaptic.impactOccurred() }
                    } label: {
                        VStack(spacing: 5) {
                            EdgeShapePreview(shape: shape).frame(width: 36, height: 28)
                            Text(shape.label).font(.system(size: 9, weight: .medium))
                                .foregroundStyle(isActive ? .black : .white.opacity(0.8))
                        }
                        .frame(width: 56, height: 56)
                        .background(isActive ? .white : .white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 16)
        }
        .frame(height: 72)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
        .padding(.horizontal, 12)
    }

    private var borderPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach([CGFloat(0), 7, 14, 25], id: \.self) { w in
                    let isActive = vm.selectedItem?.borderWidth == w
                    Button {
                        if let id = vm.selectedItemId {
                            let col = vm.selectedItem?.borderColor ?? .white
                            vm.setBorder(width: w, color: col == .clear ? .white : col, for: id)
                            lightHaptic.impactOccurred()
                        }
                    } label: {
                        Text(w == 0 ? "Off" : "\(Int(w))pt")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(isActive ? .black : .white.opacity(0.8))
                            .frame(width: 52, height: 32)
                            .background(isActive ? .white : .white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 16).padding(.top, 12)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(memoirBorderPalette, id: \.label) { entry in
                        let isActive = "\(vm.selectedItem?.borderColor ?? .clear)" == "\(entry.color)"
                                       && (vm.selectedItem?.borderWidth ?? 0) > 0
                        Button {
                            if let id = vm.selectedItemId {
                                let w = max(7, vm.selectedItem?.borderWidth ?? 7)
                                vm.setBorder(width: entry.color == .clear ? 0 : w, color: entry.color, for: id)
                                lightHaptic.impactOccurred()
                            }
                        } label: {
                            Circle()
                                .fill(entry.color == .clear ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(entry.color))
                                .frame(width: 32, height: 32)
                                .overlay(Circle().strokeBorder(isActive ? Color.warningAmber : .white.opacity(0.3),
                                                               lineWidth: isActive ? 2.5 : 1))
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 16)
            }.padding(.vertical, 10)
        }
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
        .padding(.horizontal, 12)
    }

    // MARK: Overlays

    private var processingOverlay: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView().tint(.white).controlSize(.large)
                Text("Recortando sujeto…").foregroundStyle(.white).font(.system(size: 14, weight: .medium))
            }
            .padding(28).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private func pageLoadingOverlay(_ text: String) -> some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView().tint(.white).controlSize(.large).scaleEffect(1.2)
                Text(text).foregroundStyle(.white).font(.system(size: 14, weight: .medium))
            }
            .padding(32).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
        }
        .transition(.opacity.animation(.easeInOut(duration: 0.2)))
    }

    private func loadPhotos(_ pickerItems: [PhotosPickerItem]) async {
        // Decodificar Y reducir en background — el main thread solo inserta
        let images: [UIImage] = await withTaskGroup(of: UIImage?.self) { group in
            for item in pickerItems {
                group.addTask {
                    guard let data = try? await item.loadTransferable(type: Data.self),
                          let img = UIImage(data: data) else { return nil }
                    return img.limitedToMaxDimension(1200)
                }
            }
            var result: [UIImage] = []
            for await img in group { if let img { result.append(img) } }
            return result
        }
        // pageSize, no canvasSize: este último puede ser .zero tras cambiar de página
        for image in images { vm.addPhoto(image, in: pageSize) }
        photoPickerItems = []
    }
}

// MARK: – Shared helpers (scoped to avoid conflicts)

private struct IGToolBtn: View {
    let icon: String; let label: String
    var tint: Color = .white; var active: Bool = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                ZStack {
                    if active { Circle().fill(.white.opacity(0.18)).frame(width: 46, height: 46) }
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: active ? .bold : .medium))
                        .foregroundStyle(active ? Color.sand : tint)
                        .frame(width: 46, height: 46)
                }
                Text(label).font(.system(size: 10, weight: .medium))
                    .foregroundStyle(active ? Color.sand : tint.opacity(0.85))
            }.padding(.horizontal, 4).padding(.vertical, 2)
        }.buttonStyle(.plain)
    }
}

private let memoirBorderPalette: [(label: String, color: Color)] = [
    ("Blanco", .white), ("Negro", .black),
    ("Crema",  Color(red: 0.98, green: 0.95, blue: 0.88)),
    ("Azul",   Color(red: 0.55, green: 0.80, blue: 1.0)),
    ("Rosa",   Color(red: 1.0,  green: 0.72, blue: 0.77)),
    ("Menta",  Color(red: 0.70, green: 0.95, blue: 0.80)),
    ("Arena",  Color(red: 0.93, green: 0.85, blue: 0.68)),
]

// MARK: – FREE CROP — el usuario elige exactamente de dónde a dónde recortar

struct FreeCropView: View {
    let image: UIImage
    let original: UIImage
    let onCancel: () -> Void
    let onApply: (UIImage) -> Void

    @State private var cropRect: CGRect = .zero
    @State private var dragStart: CGRect? = nil
    @State private var activeHandle: CropHandle? = nil

    private enum CropHandle { case tl, tr, bl, br, move }
    private let minSide: CGFloat = 60

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Button("Cancelar") { onCancel() }
                    .font(.system(size: 15)).foregroundStyle(.white)
                Spacer()
                Text("Recortar")
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                Spacer()
                Button("Aplicar") { apply() }
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.sand)
            }
            .padding(.horizontal, 20)
            .padding(.top, 64)
            .padding(.bottom, 16)

            GeometryReader { geo in
                let imgSize = image.size
                let scale   = min(geo.size.width / max(imgSize.width, 1),
                                  geo.size.height / max(imgSize.height, 1))
                let fitted  = CGRect(
                    x: (geo.size.width  - imgSize.width  * scale) / 2,
                    y: (geo.size.height - imgSize.height * scale) / 2,
                    width:  imgSize.width  * scale,
                    height: imgSize.height * scale
                )

                ZStack {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: fitted.width, height: fitted.height)
                        .position(x: fitted.midX, y: fitted.midY)

                    // Velo oscuro fuera del área de recorte
                    Path { p in
                        p.addRect(CGRect(origin: .zero, size: geo.size))
                        p.addRect(cropRect)
                    }
                    .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)

                    // Marco + tercios + esquinas
                    cropFrame
                }
                .contentShape(Rectangle())
                .gesture(cropGesture(fitted: fitted))
                .onAppear {
                    fittedRect = fitted
                    if cropRect == .zero { cropRect = fitted }
                }
            }

            // Restaurar original
            Button {
                onApply(original)
            } label: {
                Text("Restaurar original")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.7))
            }
            .padding(.vertical, 18)
        }
        .background(Color.black.ignoresSafeArea())
    }

    // Marco con líneas de tercios y agarres en las esquinas
    private var cropFrame: some View {
        ZStack {
            Rectangle()
                .strokeBorder(.white, lineWidth: 1.5)
                .frame(width: cropRect.width, height: cropRect.height)
                .position(x: cropRect.midX, y: cropRect.midY)

            // Tercios
            ForEach(1..<3) { i in
                Rectangle().fill(.white.opacity(0.35))
                    .frame(width: 0.5, height: cropRect.height)
                    .position(x: cropRect.minX + cropRect.width * CGFloat(i) / 3, y: cropRect.midY)
                Rectangle().fill(.white.opacity(0.35))
                    .frame(width: cropRect.width, height: 0.5)
                    .position(x: cropRect.midX, y: cropRect.minY + cropRect.height * CGFloat(i) / 3)
            }

            // Agarres de esquina
            let corners = [CGPoint(x: cropRect.minX, y: cropRect.minY),
                           CGPoint(x: cropRect.maxX, y: cropRect.minY),
                           CGPoint(x: cropRect.minX, y: cropRect.maxY),
                           CGPoint(x: cropRect.maxX, y: cropRect.maxY)]
            ForEach(0..<4, id: \.self) { i in
                Circle()
                    .fill(.white)
                    .frame(width: 14, height: 14)
                    .position(corners[i])
            }
        }
        .allowsHitTesting(false)
    }

    /// Clamp seguro: ordena los límites antes de aplicar — un rango invertido
    /// por error de coma flotante crasheaba con "lowerBound <= upperBound".
    private func clamp(_ v: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
        let lo = min(a, b), hi = max(a, b)
        return min(max(v, lo), hi)
    }

    private func cropGesture(fitted: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if activeHandle == nil {
                    activeHandle = handle(at: value.startLocation)
                    dragStart = cropRect
                }
                guard let h = activeHandle, let start = dragStart else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                var r = start

                switch h {
                case .move:
                    r.origin.x = clamp(start.minX + dx, fitted.minX, fitted.maxX - start.width)
                    r.origin.y = clamp(start.minY + dy, fitted.minY, fitted.maxY - start.height)
                case .tl:
                    let nx = clamp(start.minX + dx, fitted.minX, start.maxX - minSide)
                    let ny = clamp(start.minY + dy, fitted.minY, start.maxY - minSide)
                    r = CGRect(x: nx, y: ny, width: start.maxX - nx, height: start.maxY - ny)
                case .tr:
                    let nx = clamp(start.maxX + dx, start.minX + minSide, fitted.maxX)
                    let ny = clamp(start.minY + dy, fitted.minY, start.maxY - minSide)
                    r = CGRect(x: start.minX, y: ny, width: nx - start.minX, height: start.maxY - ny)
                case .bl:
                    let nx = clamp(start.minX + dx, fitted.minX, start.maxX - minSide)
                    let ny = clamp(start.maxY + dy, start.minY + minSide, fitted.maxY)
                    r = CGRect(x: nx, y: start.minY, width: start.maxX - nx, height: ny - start.minY)
                case .br:
                    let nx = clamp(start.maxX + dx, start.minX + minSide, fitted.maxX)
                    let ny = clamp(start.maxY + dy, start.minY + minSide, fitted.maxY)
                    r = CGRect(x: start.minX, y: start.minY, width: nx - start.minX, height: ny - start.minY)
                }
                cropRect = r
            }
            .onEnded { _ in
                activeHandle = nil
                dragStart = nil
            }
    }

    /// Qué agarre tocó el usuario: esquinas con radio generoso de 36pt,
    /// el interior mueve el área completa.
    private func handle(at p: CGPoint) -> CropHandle? {
        let radius: CGFloat = 36
        func near(_ c: CGPoint) -> Bool { hypot(p.x - c.x, p.y - c.y) < radius }
        if near(CGPoint(x: cropRect.minX, y: cropRect.minY)) { return .tl }
        if near(CGPoint(x: cropRect.maxX, y: cropRect.minY)) { return .tr }
        if near(CGPoint(x: cropRect.minX, y: cropRect.maxY)) { return .bl }
        if near(CGPoint(x: cropRect.maxX, y: cropRect.maxY)) { return .br }
        if cropRect.contains(p) { return .move }
        return nil
    }

    /// Convierte el rect en pantalla a pixeles de la imagen y recorta.
    private func apply() {
        let img = image.normalized()
        // El rect fitted se recalcula igual que en body para mapear coordenadas
        // (no podemos leer GeometryReader aquí, así que derivamos del cropRect actual)
        guard cropRect.width > 0, cropRect.height > 0 else { onCancel(); return }

        // Reconstruir fitted: la imagen escalada que contiene al cropRect.
        // cropRect siempre está dentro de fitted, y fitted conserva el aspecto.
        // Guardamos fitted implícitamente: usamos la proporción contra la imagen.
        // Para un mapeo correcto recalculamos con el tamaño que tenía el contenedor:
        // el cropRect fue clampeado a fitted, así que basta el origen de fitted.
        // → Derivación robusta: tomamos fitted del estado del primer onAppear.
        guard let fitted = fittedRect else { onCancel(); return }

        let pxPerPt = (img.size.width * img.scale) / fitted.width
        let pixelRect = CGRect(
            x: (cropRect.minX - fitted.minX) * pxPerPt,
            y: (cropRect.minY - fitted.minY) * pxPerPt,
            width: cropRect.width * pxPerPt,
            height: cropRect.height * pxPerPt
        ).integral

        guard let cg = img.cgImage?.cropping(to: pixelRect) else { onCancel(); return }
        // standardizedFormat: sin él, el JPEG encoder rechaza el formato
        // de pixel heredado (HEIC/wide-color) al persistir
        onApply(UIImage(cgImage: cg, scale: img.scale, orientation: .up).standardizedFormat())
    }

    @State private var fittedRect: CGRect? = nil
}

// Mini diagrama de líneas para cada plantilla de layout
struct LayoutPreview: View {
    let layout: CanvasViewModel.CanvasLayout

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(.white.opacity(0.85), lineWidth: 1.5)
                switch layout {
                case .one:
                    EmptyView()
                case .twoColumns:
                    Rectangle().fill(.white.opacity(0.85))
                        .frame(width: 1.5, height: h)
                case .twoRows:
                    Rectangle().fill(.white.opacity(0.85))
                        .frame(width: w, height: 1.5)
                case .grid4:
                    Rectangle().fill(.white.opacity(0.85))
                        .frame(width: 1.5, height: h)
                    Rectangle().fill(.white.opacity(0.85))
                        .frame(width: w, height: 1.5)
                }
            }
        }
    }
}

struct EdgeShapePreview: View {
    let shape: PhotoEdgeShape
    var body: some View {
        GeometryReader { _ in
            ZStack {
                Color.groupedBg.opacity(0.6).clipShape(previewShape())
                previewShape().stroke(.white.opacity(0.6), lineWidth: 1)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
    private func previewShape() -> AnyShape {
        switch shape {
        case .none:       AnyShape(Rectangle())
        case .tornBottom: AnyShape(TornBottomShape())
        case .tornTop:    AnyShape(TornTopShape())
        case .tornRight:  AnyShape(TornRightShape())
        case .tornLeft:   AnyShape(TornLeftShape())
        case .diagonalTR: AnyShape(DiagonalTRShape())
        case .diagonalBL: AnyShape(DiagonalBLShape())
        }
    }
}


/// Sticker de texto de Buddy: píldora blanca con el pin terracota (tablero «CrearEditor»).
struct BuddyTextSticker: View {
    let text: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "mappin.and.ellipse").font(.system(size: 16, weight: .bold)).foregroundStyle(Color.terracotta)
            Text(text).font(.system(size: 16, weight: .heavy)).tracking(0.5).foregroundStyle(Color.verde900)
        }
        .padding(.horizontal, 16).frame(height: 40)
        .background(.white, in: Capsule())
        .rotationEffect(.degrees(-6))
        .padding(8)
    }

    /// Imagen del sticker para ponerla en la foto.
    @MainActor static func render(_ text: String) -> UIImage? {
        let r = ImageRenderer(content: BuddyTextSticker(text: text))
        r.scale = 3
        return r.uiImage
    }
}
