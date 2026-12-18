import SwiftUI
import PhotosUI
import AuthenticationServices
import CoreLocation
import MapKit

// MARK: – Editar / crear producto de fincas (pantalla completa)
// Los cambios van directo a Apartalo (mismos productos, sin copias).

struct FincasProductRoute: Hashable {
    let farmId: String
    let product: FincasProduct?   // nil = producto nuevo
    /// Desde el lápiz de UNA presentación en el panel: el editor muestra solo esa
    /// (Keyla, 23 Nov 2026). Nil = todas.
    var focusPresentationId: String? = nil
    /// Desde "+ Agregar presentación" en la lista: abre con una presentación
    /// nueva vacía y solo esa (Keyla, 26 Nov 2026).
    var addPresentation: Bool = false
}

private func parseNumber(_ s: String) -> Double? {
    var t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "")
    if t.contains(",") && t.contains(".") { t = t.replacingOccurrences(of: ",", with: "") }   // 1,000.50
    else { t = t.replacingOccurrences(of: ",", with: ".") }                                   // 25,90
    return Double(t)
}

struct FincasProductEditView: View {
    let route: FincasProductRoute
    @Environment(\.dismiss) private var dismiss

    struct PresDraft: Identifiable, Hashable {
        var id: String            // id de fincas, o "new-…" si es nueva
        var size: String
        var unit: String
        var price: String
        var stock: String
        var visible: Bool
        var photos: [String] = []
        /// url -> id de la foto en fincas (para poder quitarla).
        var photoIds: [String: String] = [:]
        var isNew: Bool { id.hasPrefix("new-") }
    }

    @State private var name = ""
    @State private var desc = ""
    @State private var status = "draft"
    @State private var pres: [PresDraft] = []
    @State private var focusId: String? = nil
    @State private var original: [PresDraft] = []
    @State private var saving = false
    @State private var errorText: String? = nil
    // Llaves fijas por pantalla: si se reintenta "Guardar", no se crean duplicados.
    @State private var productKey = UUID().uuidString
    @State private var presKeys: [String: String] = [:]

    private var isNew: Bool { route.product == nil }
    @State private var isService = false

    // Rediseño (tableros «Editar producto» y «Agregar presentación», 2 Dic 2026). Dos modos:
    // el producto completo (foto, nombre, descripción, presentaciones, mostrar en mi ficha) o
    // una sola presentación (cantidad, precio, foto, hay stock). Lo que el servidor aún no guarda
    // (categoría, tipo, forma de entrega, varias fotos del producto) no se muestra.
    @State private var presRoute: FincasProductRoute? = nil
    @State private var confirmDelete = false
    @State private var deleting = false
    /// Foto elegida para una presentación nueva: se sube al crearla.
    @State private var pendingPhoto: UIImage? = nil
    @State private var pendingPhotoKey = UUID().uuidString
    @State private var showPresCapture = false
    @State private var showCoverCapture = false
    @State private var uploadingCover = false
    @FocusState private var editFocus: EditField?
    enum EditField { case name, desc, size, price, stock }

    private var focusedIndex: Int? { focusId.flatMap { f in pres.firstIndex { $0.id == f } } }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let k = focusedIndex { presentationForm($pres[k]) } else { productForm }
                    if let errorText {
                        Text(errorText).font(BT.footnote).foregroundStyle(Color.errorRed)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .keyboardDoneBar()
        .safeAreaInset(edge: .bottom, spacing: 0) { VStack(spacing: 0) {
            ProductBottomBar(title: focusId.map { $0.hasPrefix("new-") ? (isService ? "Agregar opción" : "Agregar presentación") : "Guardar cambios" } ?? "Guardar cambios",
                             busy: saving) {
                editFocus = nil
                Task { await save() }
            }
        }.liftsAboveKeyboard() }
        .background(Color.lienzo)
        .toolbar(.hidden, for: .navigationBar)
        .hidesBuddyTabBar()
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .onAppear(perform: fill)
        .task {
            isService = await OfferUnits.businessIsService(route.farmId)
            // Una opción nueva de un servicio empieza en «por persona», no en gramos.
            if isService, let i = pres.firstIndex(where: { $0.isNew && $0.id == focusId && $0.unit == "g" && $0.size.isEmpty }) {
                pres[i].unit = "por persona"; pres[i].size = "1"
            }
        }
        .task { await fillMissingPhotos() }
        // Al volver de editar una presentación, la lista de aquí se pone al día.
        .onReceive(NotificationCenter.default.publisher(for: .fincasProductsChanged)) { _ in
            if focusId == nil { Task { await refreshPresentations() } }
        }
        .navigationDestination(item: $presRoute) { r in FincasProductEditView(route: r) }
        .fullScreenCover(item: $photoViewer) { v in PlacePhotoViewer(photos: v.photos, inicial: v.start) }
        .photoCapture(isPresented: $showPresCapture) { datas in
            guard let d = datas.first, let k = focusedIndex else { return }
            if pres[k].isNew { pendingPhoto = UIImage(data: d) }
            else { Task { await replacePhoto(d, at: k) } }
        }
        .confirmationDialog("¿Eliminar este producto?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Eliminar producto", role: .destructive) { Task { await deleteProduct() } }
        } message: { Text("Deja de verse en tu ficha.") }
        .confirmationDialog(isService ? "¿Quitar esta opción?" : "¿Quitar esta presentación?", isPresented: Binding(get: { presToRemove != nil }, set: { if !$0 { presToRemove = nil } }),
                            titleVisibility: .visible) {
            Button(isService ? "Quitar opción" : "Quitar presentación", role: .destructive) {
                if let id = presToRemove { Task { await removePresentation(id); dismiss() } }
                presToRemove = nil
            }
        } message: { Text("Deja de verse en tu ficha. No se borra: queda como Oculta.") }
    }

    // MARK: Barra de arriba: cerrar y título

    private var topBar: some View {
        ZStack {
            Text(focusId == nil ? (isService ? "Editar servicio" : "Editar producto") : "")
                .buddyFont(16, .heavy).foregroundStyle(Color.verde900)
            HStack { CircleBackButton { dismiss() }; Spacer() }
        }
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 4)
    }

    private func sectionLabel(_ t: String, optional: Bool = false) -> some View {
        (Text(t).font(.system(size: 14, weight: .heavy))
         + Text(optional ? " (opcional)" : "").font(.system(size: 14, weight: .medium)).foregroundColor(Color.inkMuted))
            .foregroundStyle(Color.verde900)
    }

    // MARK: Producto completo (tablero «Editar producto»)

    @ViewBuilder
    private var productForm: some View {
        // Una sola foto (la portada): el servidor no guarda varias por producto todavía.
        // Sin foto se puede agregar aquí mismo (Keyla, 4 Dic 2026: servicios sin foto).
        if let cover = pres.first(where: { !$0.isNew })?.photos.first ?? route.product?.coverUrl {
            VStack(alignment: .leading, spacing: 10) {
                sectionLabel("Foto")
                HStack(alignment: .top, spacing: 10) {
                    // Tocar la portada la cambia (Keyla, 18 Dic 2026); «Ver foto» sigue en el menú.
                    Menu {
                        Button { editFocus = nil; showCoverCapture = true } label: { Label("Cambiar foto", systemImage: "camera") }
                        Button { photoViewer = PresPhotoView(photos: [cover], start: 0) } label: { Label("Ver foto", systemImage: "photo") }
                    } label: {
                    CachedImage(urlString: cover) { img in img.resizable().scaledToFill() } placeholder: { Color.paleSage }
                        .frame(width: 140, height: 140)
                        .clipShape(RoundedRectangle(cornerRadius: 20))
                        .overlay(alignment: .bottomLeading) {
                            Text("PORTADA").buddyFont(11, .heavy).foregroundStyle(Color.verde900)
                                .padding(.horizontal, 8).frame(height: 22)
                                .background(Color.white, in: Capsule()).padding(8)
                        }
                        .overlay { if uploadingCover { ZStack { Color.black.opacity(0.35); ProgressView().tint(.white) }.clipShape(RoundedRectangle(cornerRadius: 20)) } }
                    }
                    .disabled(uploadingCover)
                    .accessibilityLabel("Portada. Cambiar foto")
                    Text("Toca la foto para cambiarla. También es la foto de la primera \(isService ? "opción" : "presentación").")
                        .buddyFont(12).foregroundStyle(Color.inkMuted)
                }
            }
            .photoCapture(isPresented: $showCoverCapture) { datas in
                guard let d = datas.first, let k = pres.firstIndex(where: { !$0.isNew }) else { return }
                Task {
                    uploadingCover = true; defer { uploadingCover = false }
                    await replacePhoto(d, at: k)
                    NotificationCenter.default.post(name: .fincasProductsChanged, object: route.farmId)
                }
            }
        } else if pres.contains(where: { !$0.isNew }) {
            VStack(alignment: .leading, spacing: 10) {
                sectionLabel("Foto")
                HStack(alignment: .center, spacing: 12) {
                    RoundedRectangle(cornerRadius: 20)
                        .fill(Color(hex: "EBEBE5"))
                        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color(hex: "B9B7AE"), style: StrokeStyle(lineWidth: 2, dash: [6, 5])))
                        .overlay { if uploadingCover { ProgressView() } else { Image(systemName: "photo").buddyFont(24).foregroundStyle(Color.verde900) } }
                        .frame(width: 140, height: 140)
                    VStack(alignment: .leading, spacing: 8) {
                        Button { editFocus = nil; showCoverCapture = true } label: {
                            Text("Agregar foto").buddyFont(14, .bold).foregroundStyle(.white)
                                .padding(.horizontal, 18).frame(height: 44)
                                .background(Color.verde900, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(uploadingCover)
                        Text("Sin foto no se ve bien en Inicio.").buddyFont(12).foregroundStyle(Color.inkMuted)
                    }
                }
            }
            .photoCapture(isPresented: $showCoverCapture) { datas in
                guard let d = datas.first, let k = pres.firstIndex(where: { !$0.isNew }) else { return }
                Task {
                    uploadingCover = true; defer { uploadingCover = false }
                    await replacePhoto(d, at: k)
                    NotificationCenter.default.post(name: .fincasProductsChanged, object: route.farmId)
                }
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Nombre")
            TextField(isService ? "Ej. Paseo en bote" : "Ej. Café tostado", text: $name)
                .focused($editFocus, equals: .name)
                .buddyFont(15).foregroundStyle(Color.verde900)
                .productField(focused: editFocus == .name)
        }
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Descripción", optional: true)
            TextField("", text: $desc, axis: .vertical)
                .focused($editFocus, equals: .desc)
                .lineLimit(3...6)
                .buddyFont(15).foregroundStyle(Color.verde900)
                .padding(.horizontal, 16).padding(.vertical, 14)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(editFocus == .desc ? Color.verde900 : Color(hex: "DAD8CF"), lineWidth: editFocus == .desc ? 2 : 1))
                .onChange(of: desc) { _, v in if v.count > 300 { desc = String(v.prefix(300)) } }
            Text("\(desc.count) / 300").buddyFont(12).foregroundStyle(Color.inkMuted)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                sectionLabel(isService ? "Opciones" : "Presentaciones")
                Text(isService ? "Cada forma de cobrar, con su precio." : "Cada tamaño o tipo que vendes, con su precio.")
                    .buddyFont(13).foregroundStyle(Color.inkMuted)
            }
            let saved = pres.filter { !$0.isNew }
            if !saved.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(saved.enumerated()), id: \.element.id) { i, d in
                        Button {
                            editFocus = nil
                            presRoute = FincasProductRoute(farmId: route.farmId, product: currentProduct, focusPresentationId: d.id)
                        } label: {
                            ProductPresentationRow(photoUrl: d.photos.first ?? route.product?.coverUrl,
                                                   label: presLabel(d), price: parseNumber(d.price),
                                                   hidden: !d.visible)
                        }
                        .buttonStyle(.pressable)
                        .overlay(alignment: .top) { if i > 0 { Rectangle().fill(Color.lineaSuave).frame(height: 1) } }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 4)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
            }
            Button {
                editFocus = nil
                presRoute = FincasProductRoute(farmId: route.farmId, product: currentProduct, addPresentation: true)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").buddyFont(15, .bold)
                    Text(isService ? "Agregar opción" : "Agregar presentación").buddyFont(14, .bold)
                }
                .foregroundStyle(Color.verde900)
                .frame(maxWidth: .infinity).frame(height: 46)
                .overlay(Capsule().strokeBorder(Color(hex: "B9B7AE"), style: StrokeStyle(lineWidth: 2, dash: [6, 5])))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Mostrar en mi ficha").buddyFont(14, .bold).foregroundStyle(Color.verde900)
                Text("Si lo apagas, se guarda pero nadie lo ve.").buddyFont(12).foregroundStyle(Color.inkMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("Mostrar en mi ficha", isOn: Binding(get: { status == "active" }, set: { status = $0 ? "active" : "draft" }))
                .labelsHidden().tint(Color.success)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
        Button { confirmDelete = true } label: {
            HStack(spacing: 8) {
                if deleting { ProgressView().tint(Color.errorRed) }
                Text(isService ? "Eliminar servicio" : "Eliminar producto").buddyFont(14, .bold)
            }
            .foregroundStyle(Color.errorRed)
            .frame(maxWidth: .infinity).frame(height: 46)
        }
        .buttonStyle(.plain)
        .disabled(deleting || saving)
    }

    /// El producto con las presentaciones como están ahora (para abrir una de ellas).
    private var currentProduct: FincasProduct? { route.product }

    private func presLabel(_ d: PresDraft) -> String {
        if OfferUnits.isService(d.unit) {
            if d.unit == "por grupo", let n = parseNumber(d.size), n > 1 { return "por grupo de \(Int(n))" }
            return d.unit
        }
        let l = [d.size, d.unit].filter { !$0.isEmpty }.joined(separator: " ")
        return l.isEmpty ? "Presentación" : l
    }

    /// Al cambiar de cobro: «por grupo» pide sus asientos, los demás servicios no llevan tamaño.
    private func setSize(_ p: Binding<PresDraft>, for unit: String) {
        guard OfferUnits.isService(unit), unit != p.wrappedValue.unit else { return }
        p.wrappedValue.size = unit == "por grupo" ? "" : "1"
    }

    // MARK: Una presentación (tablero «Agregar presentación»)

    @ViewBuilder
    private func presentationForm(_ p: Binding<PresDraft>) -> some View {
        let d = p.wrappedValue
        VStack(alignment: .leading, spacing: 3) {
            ProductEyebrow(text: name)
            Text(d.isNew ? (isService ? "Nueva opción" : "Nueva presentación") : (isService ? "Editar opción" : "Editar presentación"))
                .buddyFont(22, .heavy).tracking(-0.4).foregroundStyle(Color.verde900)
                .accessibilityAddTraits(.isHeader)
        }
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel(OfferUnits.isService(d.unit) ? "Cobro" : "Cantidad")
            if !OfferUnits.isService(d.unit) {
                TextField("250", text: p.size).decimalInput(p.size)
                    .focused($editFocus, equals: .size)
                    .buddyFont(15, .bold).foregroundStyle(Color.verde900)
                    .multilineTextAlignment(.center)
                    .frame(width: 64)
                    .productField(focused: editFocus == .size)
                    .accessibilityLabel("Cantidad")
            }
            FlowLayout(spacing: 6) {
                ForEach(isService ? OfferUnits.service : OfferUnits.product, id: \.self) { u in
                    ProductChoiceChip(title: u == "unidad" ? "unid." : u, selected: d.unit == u) {
                        setSize(p, for: u)
                        p.wrappedValue.unit = u
                    }
                }
            }
        }
        // Igual que en «Nuevo servicio»: los asientos del grupo limitan la reserva.
        if d.unit == "por grupo" {
            HStack(spacing: 10) {
                TextField("4", text: p.size).keyboardType(.numberPad)
                    .focused($editFocus, equals: .size)
                    .buddyFont(15, .bold).foregroundStyle(Color.verde900)
                    .multilineTextAlignment(.center)
                    .frame(width: 64)
                    .productField(focused: editFocus == .size)
                    .accessibilityLabel("Personas por grupo")
                Text("personas por grupo (asientos)").buddyFont(14).foregroundStyle(Color.inkMuted)
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Precio")
            HStack(spacing: 8) {
                Text("S/").buddyFont(16, .heavy).foregroundStyle(Color.inkMuted)
                TextField("0.00", text: p.price).decimalInput(p.price)
                    .focused($editFocus, equals: .price)
                    .buddyFont(17, .heavy).foregroundStyle(Color.verde900)
            }
            .productField(focused: editFocus == .price)
            .onTapGesture { editFocus = .price }
        }
        // Foto: la de la presentación, la elegida (si es nueva) o la portada del producto.
        HStack(spacing: 12) {
            let url = d.photos.first ?? route.product?.coverUrl
            Group {
                if d.isNew, let pendingPhoto { Image(uiImage: pendingPhoto).resizable().scaledToFill() }
                else if uploadingPres == d.id { ProgressView().tint(Color.brand).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paleSage) }
                else {
                    CachedImage(urlString: url) { img in img.resizable().scaledToFill() } placeholder: {
                        BuddyIcon(name: .fotos, size: 20).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paleSage)
                    }
                }
            }
            .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 1) {
                Text("Foto").buddyFont(14, .bold).foregroundStyle(Color.verde900)
                Text(d.photos.isEmpty && !(d.isNew && pendingPhoto != nil) ? "Usa la portada del producto" : (isService ? "Foto de esta opción" : "Foto de esta presentación"))
                    .buddyFont(12).foregroundStyle(Color.inkMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { showPresCapture = true } label: {
                Text("Cambiar").buddyFont(13, .bold).foregroundStyle(Color.verde900)
                    .padding(.horizontal, 14).frame(height: 36)
                    .background(Color.white, in: Capsule())
                    .overlay(Capsule().stroke(Color(hex: "DAD8CF"), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(uploadingPres != nil)
        }
        // Sin stock en la app: la dueña pidió no manejarlo (Keyla, 2 Dic 2026).
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(Color.lineaSuave).frame(height: 1)
            Text("Así lo verán los viajeros").buddyFont(12, .bold).foregroundStyle(Color.inkMuted).padding(.top, 6)
            HStack {
                Text(presLabel(d)).buddyFont(14, .bold).foregroundStyle(Color.verde900)
                Spacer()
                if let v = parseNumber(d.price) {
                    Text(BuddyFormat.price(v)).buddyFont(15, .heavy).foregroundStyle(Color.verde900)
                }
            }
            .padding(.horizontal, 16).frame(height: 44)
            .background(Color.white, in: Capsule())
        }
        if !d.isNew && pres.count > 1 {
            Button { presToRemove = d.id } label: {
                Text(isService ? "Quitar opción" : "Quitar presentación").buddyFont(14, .bold)
                    .foregroundStyle(Color.errorRed).frame(maxWidth: .infinity).frame(height: 46)
            }
            .buttonStyle(.plain)
        }
    }

    /// Vuelve a leer las presentaciones del servidor (al volver de editar una).
    private func refreshPresentations() async {
        guard let pid = route.product?.id,
              let page = try? await FincasAuth.products(farmId: route.farmId, offset: 0, limit: 50),
              let p = page.items.first(where: { $0.id == pid }) else { return }
        let fresh = (p.presentations ?? []).map(Self.draft)
        // Lo que ya tenía foto (de la lectura pública) se conserva.
        pres = fresh.map { f in
            var f = f
            if f.photos.isEmpty, let old = pres.first(where: { $0.id == f.id }) { f.photos = old.photos }
            return f
        }
        original = pres
    }

    static func draft(_ x: FincasProduct.Presentation) -> PresDraft {
        PresDraft(id: x.id,
                  size: x.packSize.map { $0.truncatingRemainder(dividingBy: 1) == 0 ? String(Int($0)) : String($0) } ?? "",
                  unit: x.unit ?? "g",
                  price: x.price.map { String(format: "%.2f", $0) } ?? "",
                  stock: x.stock.map(String.init) ?? "",
                  visible: x.visible ?? true,
                  photos: (x.photos ?? []).map(\.url),
                  photoIds: Dictionary((x.photos ?? []).map { ($0.url, $0.id) }, uniquingKeysWith: { a, _ in a }))
    }

    /// «Eliminar producto»: se archiva en el servidor (nada se borra) y se vuelve a la lista.
    private func deleteProduct() async {
        guard let pid = route.product?.id else { return }
        deleting = true
        errorText = nil
        defer { deleting = false }
        do {
            try await FincasAuth.archiveProduct(farmId: route.farmId, productId: pid)
            Haptic.success()
            NotificationCenter.default.post(name: .fincasProductsChanged, object: route.farmId)
            refreshInicioAfterOwnerChange("producto")
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }

    /// «Cambiar» la foto de una presentación guardada: sube la nueva y quita la anterior.
    private func replacePhoto(_ data: Data, at k: Int) async {
        let old = pres[k].photos.first
        await upload(data, to: $pres[k])
        guard let old, pres[k].photos.contains(where: { $0 != old }), pres[k].photoIds[old] != nil else { return }
        await removePhoto(presId: pres[k].id, url: old)
        // La nueva va primero.
    }

    private func fill() {
        guard name.isEmpty, pres.isEmpty else { return }
        if let p = route.product {
            name = p.name
            desc = p.description ?? ""
            status = p.status ?? "draft"
            pres = (p.presentations ?? []).map {
                PresDraft(id: $0.id,
                          size: $0.packSize.map { $0.truncatingRemainder(dividingBy: 1) == 0 ? String(Int($0)) : String($0) } ?? "",
                          unit: $0.unit ?? "g",
                          price: $0.price.map { String(format: "%.2f", $0) } ?? "",
                          stock: $0.stock.map(String.init) ?? "",
                          visible: $0.visible ?? true,
                          photos: ($0.photos ?? []).map(\.url),
                          photoIds: Dictionary(($0.photos ?? []).map { ($0.url, $0.id) }, uniquingKeysWith: { a, _ in a }))
            }
            original = pres
            focusId = route.focusPresentationId
            if route.addPresentation {
                let id = "new-\(UUID().uuidString)"
                pres.append(PresDraft(id: id, size: "", unit: "g", price: "", stock: "", visible: true))
                focusId = id
            }
        } else {
            pres = [PresDraft(id: "new-\(UUID().uuidString)", size: "250", unit: "g", price: "", stock: "", visible: true)]
        }
    }

    /// Si el dueño subió fotos desde otra app y la lista no las trae, se toman
    /// de la lectura pública (una por presentación).
    private func fillMissingPhotos() async {
        guard let pid = route.product?.id, pres.contains(where: { $0.photos.isEmpty && !$0.isNew }) else { return }
        let pub = (try? await FincasAuth.publicProducts(farmId: route.farmId)) ?? []
        guard let match = pub.first(where: { $0.id == pid }) else { return }
        for k in pres.indices where pres[k].photos.isEmpty {
            if let url = match.presentations?.first(where: { $0.id == pres[k].id })?.photoUrl, !url.isEmpty {
                pres[k].photos = [url]
            }
        }
    }

    private func chip(_ title: String, _ value: String) -> some View {
        Button { Haptic.select(); status = value } label: {
            Text(title).font(BT.footnoteBold)
                .foregroundStyle(status == value ? Color.inkInverse : Color.brand)
                .padding(.horizontal, 14).frame(height: 38)
                .background(status == value ? Color.brand : Color.sageTint, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func presCard(_ p: Binding<PresDraft>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                // Servicio: "Cobro" sin tamaño (siempre 1) (Keyla, 29 Nov 2026).
                Text(OfferUnits.isService(p.wrappedValue.unit) ? "Cobro" : "Tamaño y unidad").frame(maxWidth: .infinity, alignment: .leading)
                Text("Precio (S/)").frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(BT.caption1).foregroundStyle(Color.inkMuted)
            HStack(spacing: 8) {
                if !OfferUnits.isService(p.wrappedValue.unit) {
                TextField("Tamaño", text: p.size).decimalInput(p.size)
                    .font(BT.callout).padding(.horizontal, 12).frame(height: 44)
                    .background(Color.canvas, in: Capsule())
                }
                Menu {
                    OfferUnitMenuItems(isService: isService) { u in
                        setSize(p, for: u)
                        p.wrappedValue.unit = u
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(p.wrappedValue.unit).foregroundStyle(Color.ink)
                        Image(systemName: "chevron.down").buddyFont(11, .bold).foregroundStyle(Color.brand)
                    }
                    .font(BT.callout).padding(.horizontal, 12).frame(height: 44)
                    .background(Color.canvas, in: Capsule())
                }
                TextField("S/ precio", text: p.price).decimalInput(p.price)
                    .font(BT.callout).padding(.horizontal, 12).frame(height: 44)
                    .background(Color.canvas, in: Capsule())
            }
            Text(OfferUnits.isService(p.wrappedValue.unit) ? "Cupos (opcional)" : "Stock (unidades, opcional)").font(BT.caption1).foregroundStyle(Color.inkMuted)
            HStack(spacing: 8) {
                TextField("Stock", text: p.stock).keyboardType(.numberPad)
                    .font(BT.callout).padding(.horizontal, 12).frame(height: 44)
                    .background(Color.canvas, in: Capsule())
                Toggle(isOn: p.visible) {
                    Text(p.wrappedValue.visible ? "Visible" : "Oculta").font(BT.footnote).foregroundStyle(Color.ink)
                }
                .tint(Color.brand)
                .fixedSize()
            }
            photoRow(p)
        }
        .padding(14)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.lg))
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: Radius.lg))
        .contextMenu {
            if pres.count > 1 {
                Button(role: .destructive) { presToRemove = p.wrappedValue.id } label: { Label("Quitar presentación", systemImage: "trash") }
            }
        }
        .cardShadow()
    }

    // MARK: Fotos de la presentación (máx. 3; se suben al instante)
    @State private var uploadingPres: String? = nil

    @ViewBuilder
    private func photoRow(_ p: Binding<PresDraft>) -> some View {
        let d = p.wrappedValue
        VStack(alignment: .leading, spacing: 8) {
            Text("Fotos (\(d.photos.count) de 3)").font(BT.caption1).foregroundStyle(Color.inkMuted)
            HStack(spacing: 8) {
                ForEach(d.photos, id: \.self) { url in
                    // Más grande (Keyla, 23 Nov 2026): 96 pt.
                    CachedImage(urlString: url) { img in img.resizable().scaledToFill() } placeholder: { Color.paleSage }
                        .frame(width: 96, height: 96)
                        .background(Color.paleSage.opacity(0.4))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .contentShape(RoundedRectangle(cornerRadius: 12))
                        .onTapGesture { photoViewer = PresPhotoView(photos: d.photos, start: d.photos.firstIndex(of: url) ?? 0) }
                        .accessibilityLabel("Foto \((d.photos.firstIndex(of: url) ?? 0) + 1) de \(d.photos.count)")
                        .accessibilityAddTraits(.isButton)
                        .contextMenu {
                            Button(role: .destructive) {
                                if d.photoIds[url] != nil { photoToRemove = (d.id, url) }
                                else { errorText = "Esta foto todavía no se puede quitar desde Buddy. Pronto se podrá." }
                            } label: { Label("Quitar foto", systemImage: "trash") }
                        }
                }
                if uploadingPres == d.id {
                    ProgressView().tint(Color.brand)
                        .frame(width: 96, height: 96)
                        .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 12))
                } else if d.photos.count < 3 && !d.isNew && route.product != nil {
                    PresPhotoPicker { data in Task { await upload(data, to: p) } }
                }
                Spacer(minLength: 0)
            }
            if d.isNew || route.product == nil {
                Text("Guarda el producto para poder subir fotos.").font(BT.caption1).foregroundStyle(Color.inkMuted)
            }
        }
    }

    @State private var photoToRemove: (pres: String, url: String)? = nil
    @State private var presToRemove: String? = nil
    struct PresPhotoView: Identifiable { let id = UUID(); let photos: [String]; let start: Int }
    @State private var photoViewer: PresPhotoView? = nil

    private func removePresentation(_ id: String) async {
        guard let k = pres.firstIndex(where: { $0.id == id }) else { return }
        if pres[k].isNew { pres.remove(at: k); return }
        guard let productId = route.product?.id else { return }
        errorText = nil
        do {
            try await FincasAuth.updatePresentation(farmId: route.farmId, productId: productId, presentationId: id, fields: ["visible": false])
            pres.remove(at: k)
            original.removeAll { $0.id == id }
            Haptic.success()
            NotificationCenter.default.post(name: .fincasProductsChanged, object: route.farmId)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func removePhoto(presId: String, url: String) async {
        guard let productId = route.product?.id, let k = pres.firstIndex(where: { $0.id == presId }),
              let photoId = pres[k].photoIds[url] else { return }
        errorText = nil
        // Mismo indicador que al subir: la foto tarda en quitarse con mala señal.
        uploadingPres = presId
        defer { uploadingPres = nil }
        do {
            try await FincasAuth.deletePresentationPhoto(farmId: route.farmId, productId: productId,
                                                         presentationId: presId, photoId: photoId)
            pres[k].photos.removeAll { $0 == url }
            pres[k].photoIds[url] = nil
            if let o = original.firstIndex(where: { $0.id == presId }) {
                original[o].photos = pres[k].photos; original[o].photoIds = pres[k].photoIds
            }
            Haptic.success()
            NotificationCenter.default.post(name: .fincasProductsChanged, object: route.farmId)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func upload(_ data: Data, to p: Binding<PresDraft>) async {
        guard let productId = route.product?.id, let img = UIImage(data: data) else { return }
        // Máx. 1600 px y JPEG 0.8: liviano para la señal de Villa Rica.
        let maxSide: CGFloat = 1600
        let scale = min(1, maxSide / max(img.size.width, img.size.height))
        let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
        let resized = UIGraphicsImageRenderer(size: size).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = resized.jpegData(compressionQuality: 0.8) else { return }
        uploadingPres = p.wrappedValue.id
        errorText = nil
        defer { uploadingPres = nil }
        do {
            let up = try await FincasAuth.uploadPresentationPhoto(farmId: route.farmId, productId: productId,
                                                                   presentationId: p.wrappedValue.id,
                                                                   jpeg: jpeg, key: UUID().uuidString)
            if !up.url.isEmpty {
                p.wrappedValue.photos.append(up.url)
                if let id = up.id { p.wrappedValue.photoIds[up.url] = id }
            }
            Haptic.success()
            NotificationCenter.default.post(name: .fincasProductsChanged, object: nil)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func field(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(BT.footnoteBold).foregroundStyle(Color.ink)
            TextField(placeholder, text: text)
                .font(BT.callout)
                .padding(.horizontal, 16).frame(height: 50)
                .background(Color.surface, in: Capsule())
                .cardShadow()
        }
    }

    /// Valida una presentación y la convierte al formato del API.
    private func payload(_ d: PresDraft) -> [String: Any]? {
        guard let size = OfferUnits.savedSize(unit: d.unit, typed: parseNumber(d.size)) else {
            errorText = d.unit == "por grupo" ? "Escribe cuántas personas entran en el grupo, por ejemplo 4." : "El tamaño debe ser mayor que 0."
            return nil
        }
        guard let price = parseNumber(d.price), price >= 0 else { errorText = "Escribe el precio en soles, por ejemplo 25.90."; return nil }
        var out: [String: Any] = ["packSize": size, "unit": d.unit, "price": (price * 100).rounded() / 100, "visible": d.visible]
        // No se manda stock: el que tenga el servidor queda igual (Keyla, 2 Dic 2026).
        return out
    }

    private func save() async {
        errorText = nil
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { errorText = "Escribe el nombre del producto."; return }
        var payloads: [(PresDraft, [String: Any])] = []
        // Cada pantalla guarda solo lo suyo (2 Dic 2026): la de una presentación, esa;
        // la del producto, nombre, descripción y estado (las presentaciones se guardan en su pantalla).
        let toSave = focusId.map { f in pres.filter { $0.id == f } } ?? (isNew ? pres : [])
        for d in toSave { guard let p = payload(d) else { return }; payloads.append((d, p)) }
        saving = true
        defer { saving = false }
        do {
            let farm = route.farmId
            var productId = route.product?.id ?? ""
            if isNew {
                productId = try await FincasAuth.createProduct(farmId: farm, name: trimmed, description: desc, key: productKey)
                if status != "draft" { try await FincasAuth.updateProduct(farmId: farm, productId: productId, fields: ["status": status]) }
            } else if let p = route.product,
                      trimmed != p.name || desc != (p.description ?? "") || status != (p.status ?? "draft") {
                try await FincasAuth.updateProduct(farmId: farm, productId: productId,
                                                   fields: ["name": trimmed, "description": desc, "status": status])
            }
            for (d, body) in payloads {
                if d.isNew {
                    let key = presKeys[d.id] ?? UUID().uuidString
                    presKeys[d.id] = key
                    let newId = try await FincasAuth.createPresentation(farmId: farm, productId: productId, fields: body, key: key)
                    // La foto elegida antes de crearla (tablero «Agregar presentación», 2 Dic 2026).
                    if let newId, let img = pendingPhoto,
                       let jpg = img.limitedToMaxDimension(1600).jpegData(compressionQuality: 0.8) {
                        _ = try await FincasAuth.uploadPresentationPhoto(farmId: farm, productId: productId, presentationId: newId,
                                                                          jpeg: jpg, key: pendingPhotoKey)
                    }
                } else if original.first(where: { $0.id == d.id }) != d {
                    try await FincasAuth.updatePresentation(farmId: farm, productId: productId, presentationId: d.id, fields: body)
                }
            }
            Haptic.success()
            NotificationCenter.default.post(name: .fincasProductsChanged, object: farm)
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
