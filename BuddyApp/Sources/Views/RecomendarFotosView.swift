import SwiftUI
import PhotosUI
import AuthenticationServices
import CoreLocation
import MapKit

// MARK: - Recomendar: solo fotos (sin editor)

/// Después de elegir el lugar que recomienda, la persona solo agrega fotos
/// (Keyla, 25 Nov 2026: el editor confundía). Reusa la tarjeta "Añadir foto"
/// del dueño en Mi negocio (DashedAddTile + selector de fotos).
struct RecomendarFotosView: View {
    /// Journey ya creado (flujo antiguo) o un borrador que se crea al publicar.
    var journey: APIJourney? = nil
    var draft: RecommendDraft? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var showCapture = false
    @State private var photos: [UIImage] = []
    @State private var loading = false
    private let maxPhotos = 10
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 8)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    Text(draft?.title ?? journey?.spot?.name ?? journey?.title ?? "Tu recomendación")
                        .font(BT.title2).foregroundStyle(Color.ink)
                    Text("Agrega fotos de este lugar para recomendarlo.")
                        .font(BT.callout).foregroundStyle(Color.inkMuted)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                        ForEach(photos.indices, id: \.self) { i in
                            Image(uiImage: photos[i])
                                .resizable().scaledToFill()
                                .frame(width: 115, height: 115)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(alignment: .topTrailing) {
                                    Button { photos.remove(at: i) } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 20))
                                            .foregroundStyle(.white, .black.opacity(0.55))
                                    }
                                    .padding(4)
                                    .accessibilityLabel("Quitar foto")
                                }
                        }
                        if photos.count < maxPhotos {
                            Button { showCapture = true } label: {
                                DashedAddTile(title: "Añadir foto", loading: loading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(Spacing.edge)
            }
            .background(Color.canvas)
            .safeAreaInset(edge: .bottom) {
                Button {
                    Haptic.medium()
                    publish()
                } label: {
                    Text("Publicar")
                        .font(BT.footnoteBold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(photos.isEmpty ? Color.inkMuted : Color.ink)
                        .foregroundStyle(Color.inkInverse)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(photos.isEmpty)
                .padding(.horizontal, Spacing.edge)
                .padding(.bottom, Spacing.sm)
                .background(Color.canvas)
            }
            .navigationTitle("Recomendar lugar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.surface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { Haptic.light(); dismiss() } label: { Image(systemName: "chevron.left").fontWeight(.semibold).frame(width: 44, height: 44).backHitArea() }
                        .accessibilityLabel("Atrás")
                }
            }
        }
        .photoCapture(isPresented: $showCapture, maxCount: max(1, maxPhotos - photos.count)) { datas in
            let added = datas.compactMap { UIImage(data: $0) }
            photos.append(contentsOf: added.prefix(maxPhotos - photos.count))
        }
    }

    /// Guarda cada foto como página y publica en segundo plano: el aviso de
    /// subida (UploadStatusBanner) muestra el avance y permite reintentar.
    private func publish() {
        let imgs = photos
        guard !imgs.isEmpty else { return }
        let existing = journey; let d = draft
        dismiss()
        Task {
            // Recién aquí se crean el lugar (si es nuevo) y la recomendación.
            var j = existing
            if j == nil, let d {
                var spotId = d.spotId
                if spotId == nil, let name = d.newName {
                    spotId = try? await APIClient.shared.proposeSpot(name: name, lat: d.lat, lng: d.lng, categoryId: d.categoryId).id
                }
                guard let spotId else { return }
                j = try? await APIClient.shared.createJourney(spotId: spotId, attachToTrip: false)
            }
            guard let j else { return }
            let jId = j.id
            let pages = imgs.compactMap { MemoirPersistence.shared.photoPage($0, journeyId: jId) }
            guard !pages.isEmpty else { return }
            MemoirPersistence.shared.save(pages, journeyId: jId)
            try? await APIClient.shared.publishJourney(journeyId: jId, tripId: j.tripId, pages: pages)
            await MainActor.run {
                Haptic.success()
                NotificationCenter.default.post(name: .journeyPublished, object: jId)
            }
        }
    }
}


/// Ruta al mapa de un lugar para recomendarlo con fotos.
struct RecommendPlaceRoute: Hashable { let card: APIPlaceCard }
