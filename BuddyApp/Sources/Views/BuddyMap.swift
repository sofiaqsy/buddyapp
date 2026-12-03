import SwiftUI
import MapKit
import GoogleMaps

// MARK: - BuddyMap: el ÚNICO mapa de la app (Keyla, 1 Dic 2026)
//
// Todas las pantallas usan este componente; ninguna habla con Google Maps ni con
// MapKit directamente. Con clave de Google (Config/Secrets.xcconfig) dibuja Google
// Maps; sin clave, Apple Maps con el mismo comportamiento. Cada pantalla decide
// cómo se ven sus pines (`BuddyMapPin.content`) y qué hacer con los eventos.

enum GoogleMapsConfig {
    static let apiKey: String? = {
        let k = (Bundle.main.object(forInfoDictionaryKey: "GMSApiKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return k.isEmpty || k.hasPrefix("$(") ? nil : k
    }()
    static var isAvailable: Bool { apiKey != nil }

    /// Una sola vez, al abrir la app.
    static func start() {
        guard let key = apiKey else { return }
        GMSServices.provideAPIKey(key)
    }
}

/// Un pin del mapa. `content(selected)` es la vista del pin (la de cada pantalla).
struct BuddyMapPin: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    var accessibilityLabel: String = ""
    /// Cambiarlo fuerza a redibujar el pin (p. ej. cambió su foto o su estado).
    var revision: String = ""
    /// Qué punto del dibujo cae sobre la coordenada: `.bottom` para pines en gota.
    var anchor: UnitPoint = .center
    let content: (_ selected: Bool) -> AnyView

    init<V: View>(id: String, coordinate: CLLocationCoordinate2D, accessibilityLabel: String = "",
                  revision: String = "", anchor: UnitPoint = .center,
                  @ViewBuilder content: @escaping (_ selected: Bool) -> V) {
        self.id = id
        self.coordinate = coordinate
        self.accessibilityLabel = accessibilityLabel
        self.revision = revision
        self.anchor = anchor
        self.content = { AnyView(content($0)) }
    }
}

/// Un lugar propio del mapa (de Google o de Apple) que el usuario tocó.
struct BuddyMapPlace: Equatable {
    let title: String?
    let coordinate: CLLocationCoordinate2D
    static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
    }
}

struct BuddyMap: View {
    @Binding var camera: MapCameraPosition
    var pins: [BuddyMapPin] = []
    var selectedId: String? = nil
    /// Punto azul de "tu ubicación".
    var showsUserLocation = true
    /// false = mapa de muestra (no se mueve ni se toca), p. ej. en un chat.
    var interactive = true
    /// Mostrar y dejar tocar los lugares propios del mapa (cafés, plazas…).
    /// Apagado por defecto: los lugares son los de Buddy y salían repetidos.
    var showsMapPlaces = false

    var onTapPin: ((String) -> Void)? = nil
    var onTapEmpty: (() -> Void)? = nil
    var onLongPress: ((CLLocationCoordinate2D) -> Void)? = nil
    /// El mapa empezó a moverse; `true` si fue el dedo del usuario.
    var onMoveStart: ((Bool) -> Void)? = nil
    /// El mapa se detuvo: la región visible.
    var onCameraIdle: ((MKCoordinateRegion) -> Void)? = nil
    var onTapMapPlace: ((BuddyMapPlace) -> Void)? = nil

    var body: some View {
        if GoogleMapsConfig.isAvailable {
            GoogleBuddyMap(map: self)
        } else {
            AppleBuddyMap(map: self)
        }
    }
}

// MARK: - Google Maps

private struct GoogleBuddyMap: UIViewRepresentable {
    let map: BuddyMap

    func makeCoordinator() -> Coordinator { Coordinator(map) }

    func makeUIView(context: Context) -> GMSMapView {
        let options = GMSMapViewOptions()
        options.camera = GMSCameraPosition(latitude: -10.7351432, longitude: -75.2676019, zoom: 14)
        let view = GMSMapView(options: options)
        view.delegate = context.coordinator
        view.settings.myLocationButton = false   // cada pantalla tiene su botón
        view.settings.rotateGestures = false
        view.settings.tiltGestures = false
        view.settings.compassButton = false
        context.coordinator.view = view
        return view
    }

    func updateUIView(_ view: GMSMapView, context: Context) {
        let c = context.coordinator
        c.map = map
        // Solo si cambia y con permiso: sin permiso, ponerlo en cada
        // actualización hacía que Google pidiera la ubicación otra vez, eso
        // volvía a actualizar la vista y la app quedaba trabada al 100 % de CPU
        // (Agregar ubicación sin GPS, 2 Dic 2026).
        let status = CLLocationManager().authorizationStatus
        let wantsMe = map.showsUserLocation && (status == .authorizedWhenInUse || status == .authorizedAlways)
        if view.isMyLocationEnabled != wantsMe { view.isMyLocationEnabled = wantsMe }
        if view.isUserInteractionEnabled != map.interactive {
            view.settings.setAllGesturesEnabled(map.interactive)
            view.isUserInteractionEnabled = map.interactive
            view.settings.rotateGestures = false
            view.settings.tiltGestures = false
        }
        c.applyStyle()
        c.syncMarkers()
        c.applyCameraIfNeeded()
    }

    final class Coordinator: NSObject, GMSMapViewDelegate {
        var map: BuddyMap
        weak var view: GMSMapView?
        private var markers: [String: GMSMarker] = [:]
        private var drawn: [String: String] = [:]     // id → "seleccionado|revisión" dibujado
        private var lastCamera: MapCameraPosition?
        private var lastPinIds: [String] = []
        private var styleShowsPlaces: Bool?

        init(_ map: BuddyMap) { self.map = map }

        // Estilo: calles, ríos y nombres de ciudad siempre; lugares del mapa solo si se piden.
        func applyStyle() {
            guard let view, styleShowsPlaces != map.showsMapPlaces else { return }
            styleShowsPlaces = map.showsMapPlaces
            let json = map.showsMapPlaces
                ? #"[{"featureType":"transit","elementType":"labels.icon","stylers":[{"visibility":"off"}]}]"#
                : #"[{"featureType":"poi","stylers":[{"visibility":"off"}]},{"featureType":"transit","elementType":"labels.icon","stylers":[{"visibility":"off"}]}]"#
            view.mapStyle = try? GMSMapStyle(jsonString: json)
        }

        // MARK: pines
        func syncMarkers() {
            guard let view else { return }
            let wanted = Set(map.pins.map(\.id))
            for (id, m) in markers where !wanted.contains(id) {
                m.map = nil; markers[id] = nil; drawn[id] = nil
            }
            for (i, pin) in map.pins.enumerated() {
                let selected = pin.id == map.selectedId
                let m = markers[pin.id] ?? {
                    let m = GMSMarker(position: pin.coordinate)
                    m.groundAnchor = CGPoint(x: 0.5, y: 0.5)
                    m.userData = pin.id
                    m.map = view
                    markers[pin.id] = m
                    return m
                }()
                m.position = pin.coordinate
                // El elegido queda encima; los demás en el orden que dio la pantalla.
                m.zIndex = selected ? 100_000 : Int32(i)
                let key = "\(selected)|\(pin.revision)"
                if drawn[pin.id] != key {
                    m.tracksViewChanges = true
                    let v = Self.render(pin.content(selected))
                    m.iconView = v
                    // El dibujo lleva 12 pt de aire alrededor: el ancla se corre a la punta real.
                    let h = max(v.bounds.height, 1), w = max(v.bounds.width, 1)
                    m.groundAnchor = CGPoint(x: (12 + pin.anchor.x * (w - 24)) / w,
                                             y: (12 + pin.anchor.y * (h - 24)) / h)
                    m.accessibilityLabel = pin.accessibilityLabel
                    drawn[pin.id] = key
                    // Un pin quieto no se redibuja en cada cuadro.
                    DispatchQueue.main.async { m.tracksViewChanges = false }
                }
            }
        }

        private static func render(_ content: AnyView) -> UIView {
            let host = UIHostingController(rootView: content.fixedSize().padding(12))
            // Sin márgenes de pantalla (notch): empujaban el pin y se cortaba arriba.
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            // El dibujo no recibe toques: si no, se tragaba el toque y el pin
            // no se podía elegir (Keyla, 2 Dic 2026). Google detecta el toque al marcador.
            host.view.isUserInteractionEnabled = false
            let size = host.sizeThatFits(in: CGSize(width: 600, height: 400))
            host.view.frame = CGRect(origin: .zero, size: size)
            host.view.layoutIfNeeded()
            return host.view
        }

        // MARK: cámara
        func applyCameraIfNeeded() {
            guard let view else { return }
            let target = map.camera
            // .automatic encuadra los pines: si cambian (otro filtro) se vuelve a encuadrar.
            let pinIds = map.pins.map(\.id)
            let pinsChanged = target.region == nil && !target.followsUserLocation && pinIds != lastPinIds
            lastPinIds = pinIds
            guard target != lastCamera || pinsChanged else { return }
            let first = lastCamera == nil
            lastCamera = target
            let update: GMSCameraUpdate?
            if let r = target.region {
                let ne = CLLocationCoordinate2D(latitude: r.center.latitude + r.span.latitudeDelta / 2,
                                                longitude: r.center.longitude + r.span.longitudeDelta / 2)
                let sw = CLLocationCoordinate2D(latitude: r.center.latitude - r.span.latitudeDelta / 2,
                                                longitude: r.center.longitude - r.span.longitudeDelta / 2)
                update = .fit(GMSCoordinateBounds(coordinate: ne, coordinate: sw), withPadding: 0)
            } else if target.followsUserLocation, let me = LocationService.current?.userLocation?.coordinate {
                update = .setTarget(me, zoom: 15)
            } else if !map.pins.isEmpty {
                // .automatic: que se vean todos los pines.
                var b = GMSCoordinateBounds()
                for p in map.pins { b = b.includingCoordinate(p.coordinate) }
                update = map.pins.count == 1 ? .setTarget(map.pins[0].coordinate, zoom: 15) : .fit(b, withPadding: 60)
            } else {
                update = nil
            }
            guard let update else { return }
            if first || !map.interactive { view.moveCamera(update) } else { view.animate(with: update) }
        }

        // MARK: eventos
        func mapView(_ mapView: GMSMapView, willMove gesture: Bool) {
            // Movido con el dedo: la próxima orden de cámara se aplica aunque sea la misma
            // de antes (p. ej. tocar "mi ubicación" dos veces).
            // Antes se ponía en nil y la siguiente actualización de la pantalla (p. ej.
            // el pin que se levanta) volvía a aplicar la cámara vieja: el mapa
            // regresaba solo mientras se arrastraba (Keyla, 2 Dic 2026). Ahora la
            // cámara actual queda como ya aplicada; una orden nueva sí se aplica.
            if gesture { lastCamera = map.camera }
            map.onMoveStart?(gesture)
        }

        func mapView(_ mapView: GMSMapView, idleAt position: GMSCameraPosition) {
            let b = GMSCoordinateBounds(region: mapView.projection.visibleRegion())
            let center = CLLocationCoordinate2D(latitude: (b.northEast.latitude + b.southWest.latitude) / 2,
                                                longitude: (b.northEast.longitude + b.southWest.longitude) / 2)
            let span = MKCoordinateSpan(latitudeDelta: abs(b.northEast.latitude - b.southWest.latitude),
                                        longitudeDelta: abs(b.northEast.longitude - b.southWest.longitude))
            map.onCameraIdle?(MKCoordinateRegion(center: center, span: span))
        }

        func mapView(_ mapView: GMSMapView, didTap marker: GMSMarker) -> Bool {
            if let id = marker.userData as? String { map.onTapPin?(id) }
            return true   // sin la ventanita de Google
        }

        func mapView(_ mapView: GMSMapView, didTapAt coordinate: CLLocationCoordinate2D) {
            map.onTapEmpty?()
        }

        func mapView(_ mapView: GMSMapView, didLongPressAt coordinate: CLLocationCoordinate2D) {
            map.onLongPress?(coordinate)
        }

        func mapView(_ mapView: GMSMapView, didTapPOIWithPlaceID placeID: String, name: String, location: CLLocationCoordinate2D) {
            guard map.showsMapPlaces else { return }
            map.onTapMapPlace?(BuddyMapPlace(title: name.replacingOccurrences(of: "\n", with: " "), coordinate: location))
        }
    }
}

// MARK: - Apple Maps (respaldo sin clave)

private struct AppleBuddyMap: View {
    let map: BuddyMap
    @State private var feature: MapFeature?
    @State private var moving = false

    var body: some View {
        Map(position: map.$camera, selection: $feature) {
            ForEach(map.pins.sorted { $0.id != map.selectedId && $1.id == map.selectedId }) { pin in
                Annotation("", coordinate: pin.coordinate, anchor: pin.anchor) {
                    pin.content(pin.id == map.selectedId)
                        .contentShape(Rectangle())
                        .highPriorityGesture(TapGesture().onEnded { map.onTapPin?(pin.id) })
                        .accessibilityLabel(pin.accessibilityLabel)
                        .accessibilityAddTraits(.isButton)
                }
                .annotationTitles(.hidden)
            }
            if map.showsUserLocation { UserAnnotation() }
        }
        .mapStyle(.standard(elevation: .flat,
                            pointsOfInterest: map.showsMapPlaces ? .all : .excludingAll,
                            showsTraffic: false))
        .mapControls { }
        .disabled(!map.interactive)
        .onMapCameraChange(frequency: .continuous) { _ in
            guard !moving else { return }
            moving = true
            map.onMoveStart?(true)
        }
        .onMapCameraChange(frequency: .onEnd) { ctx in
            moving = false
            map.onCameraIdle?(ctx.region)
        }
        .onChange(of: feature) { _, f in
            guard let f else { return }
            map.onTapMapPlace?(BuddyMapPlace(title: f.title, coordinate: f.coordinate))
        }
        .onTapGesture { map.onTapEmpty?() }
    }
}

// MARK: - Pines de uso común

extension BuddyMapPin {
    /// Un punto de color (ubicación compartida en un chat, un solo lugar).
    static func dot(id: String, coordinate: CLLocationCoordinate2D, color: Color = .teal, label: String = "") -> BuddyMapPin {
        BuddyMapPin(id: id, coordinate: coordinate, accessibilityLabel: label) { _ in
            ZStack {
                Circle().fill(color).frame(width: 16, height: 16)
                Circle().fill(.white).frame(width: 7, height: 7)
            }
            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
        }
    }

    /// Pin clásico con el ícono de ubicación de Buddy (un destino o lugar sin categoría).
    static func marker(id: String, coordinate: CLLocationCoordinate2D, color: Color = .brand, label: String = "") -> BuddyMapPin {
        BuddyMapPin(id: id, coordinate: coordinate, accessibilityLabel: label) { _ in
            LocationPin(size: 30).foregroundStyle(color)
                .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
        }
    }
}
