import CoreLocation
import Flutter
import MapKit
import UIKit

// The Nearby tab (lib/screens/nearby_screen.dart, lib/services/places_service.dart):
// finds playgrounds and other places for kids with Apple Maps, gets the
// phone's position, opens Apple Maps for directions, and draws the map
// (PlacesMapView below, a Flutter platform view).
//
// Apple has no "playground" category, so playgrounds come from text
// searches ("playground", "Spielplatz", ...; the words are chosen in Dart).
// Parks, zoos, swimming and the rest are real categories. The position is
// used only on the phone and in these searches to Apple; nothing is kept.
final class PlacesPlugin: NSObject, CLLocationManagerDelegate {
  static let shared = PlacesPlugin()

  private let manager = CLLocationManager()
  // Everyone asking for the position while one request runs gets its answer.
  private var waiting: [FlutterResult] = []

  override init() {
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.playground.tracker/places", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "locationStatus": result(shared.status())
      case "currentLocation": shared.locate(result)
      case "search": shared.search(args, result: result)
      case "findArea": shared.findArea(args, result: result)
      case "openInMaps": shared.openInMaps(args, result: result)
      case "openSettings":
        if let url = URL(string: UIApplication.openSettingsURLString) {
          UIApplication.shared.open(url)
        }
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
    registrar.register(
      PlacesMapFactory(messenger: registrar.messenger()),
      withId: "com.playground.tracker/places_map")
  }

  // MARK: - Position

  /// "ask" before the first prompt, "denied" when the user (or Screen Time,
  /// or Location Services being off) said no, otherwise "ok".
  private func status() -> String {
    switch manager.authorizationStatus {
    case .notDetermined: return "ask"
    case .denied, .restricted: return "denied"
    default: return "ok"
    }
  }

  private func locate(_ result: @escaping FlutterResult) {
    waiting.append(result)
    guard waiting.count == 1 else { return }
    switch status() {
    case "ask": manager.requestWhenInUseAuthorization()  // goes on in authorizationChanged
    case "denied": finishLocate(FlutterError(code: "DENIED", message: nil, details: nil))
    default: manager.requestLocation()
    }
  }

  private func authorizationChanged() {
    guard !waiting.isEmpty else { return }
    switch status() {
    case "ask": return  // the prompt is still up
    case "denied": finishLocate(FlutterError(code: "DENIED", message: nil, details: nil))
    default: manager.requestLocation()
    }
  }

  private func finishLocate(_ value: Any?) {
    let results = waiting
    waiting = []
    results.forEach { $0(value) }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    authorizationChanged()
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let l = locations.last, !waiting.isEmpty else { return }
    finishLocate([
      "lat": l.coordinate.latitude,
      "lon": l.coordinate.longitude,
      "accuracy": l.horizontalAccuracy,
    ])
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    guard !waiting.isEmpty else { return }
    let denied = (error as? CLError)?.code == .denied
    finishLocate(FlutterError(
      code: denied ? "DENIED" : "UNAVAILABLE", message: error.localizedDescription, details: nil))
  }

  // MARK: - Search

  /// Our names for Apple's categories; Dart asks with these and gets them
  /// back on each place. The iOS 18 ones are simply missing on older phones.
  private static let categories: [(String, MKPointOfInterestCategory)] = {
    var t: [(String, MKPointOfInterestCategory)] = [
      ("park", .park), ("nationalPark", .nationalPark), ("beach", .beach),
      ("campground", .campground), ("zoo", .zoo), ("aquarium", .aquarium),
      ("amusementPark", .amusementPark), ("museum", .museum), ("library", .library),
      ("theater", .theater), ("movieTheater", .movieTheater), ("stadium", .stadium),
      ("fitnessCenter", .fitnessCenter), ("restaurant", .restaurant), ("cafe", .cafe),
      ("school", .school),
    ]
    if #available(iOS 18.0, *) {
      t += [
        ("swimming", .swimming), ("fairground", .fairground), ("miniGolf", .miniGolf),
        ("bowling", .bowling), ("goKart", .goKart), ("rockClimbing", .rockClimbing),
        ("skatePark", .skatePark), ("skating", .skating), ("planetarium", .planetarium),
        ("hiking", .hiking), ("castle", .castle), ("soccer", .soccer),
      ]
    }
    return t
  }()

  private static func category(named name: String) -> MKPointOfInterestCategory? {
    categories.first { $0.0 == name }?.1
  }

  private static func name(of category: MKPointOfInterestCategory?) -> String {
    guard let category = category else { return "" }
    return categories.first { $0.1 == category }?.0 ?? ""
  }

  private static func number(_ value: Any?) -> Double? {
    (value as? NSNumber)?.doubleValue
  }

  /// Text searches plus one category search around a point, merged.
  /// "queries" are searched as they are (playgrounds have no category);
  /// "filtered" only among the chip's categories, so "zoo" finds zoos and not
  /// a pet shop called Zoo. The category search alone only reaches
  /// MKLocalPointsOfInterestRequest.maxRadius; the filtered text searches
  /// cover the whole radius (a zoo across town). A search with no results is
  /// not an error; only when every search failed is one returned
  /// ("THROTTLED" when Apple asks us to slow down, else "FAILED").
  private func search(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let lat = Self.number(args["lat"]), let lon = Self.number(args["lon"]) else {
      result(FlutterError(code: "BAD_ARGS", message: nil, details: nil))
      return
    }
    let radius = Self.number(args["radius"]) ?? 3000
    let center = CLLocationCoordinate2D(latitude: lat, longitude: lon)
    let region = MKCoordinateRegion(
      center: center, latitudinalMeters: radius * 2, longitudinalMeters: radius * 2)

    let wanted = (args["categories"] as? [String] ?? []).compactMap(Self.category(named:))
    let filter = wanted.isEmpty ? nil : MKPointOfInterestFilter(including: wanted)

    var searches: [MKLocalSearch] = []
    func text(_ query: String, _ filter: MKPointOfInterestFilter?) {
      let request = MKLocalSearch.Request()
      request.naturalLanguageQuery = query
      request.region = region
      request.resultTypes = .pointOfInterest
      request.pointOfInterestFilter = filter
      if #available(iOS 18.0, *) { request.regionPriority = .required }
      searches.append(MKLocalSearch(request: request))
    }
    for query in args["queries"] as? [String] ?? [] { text(query, nil) }
    // Without any of the chip's categories on this iOS, a filtered word
    // would find anything with that name: skipped.
    if let filter = filter {
      for query in args["filtered"] as? [String] ?? [] { text(query, filter) }
    }
    if let filter = filter {
      let request = MKLocalPointsOfInterestRequest(
        center: center, radius: min(radius, MKLocalPointsOfInterestRequest.maxRadius))
      request.pointOfInterestFilter = filter
      searches.append(MKLocalSearch(request: request))
    }
    guard !searches.isEmpty else { result([]); return }

    var items: [MKMapItem] = []
    var failures: [Error] = []
    let group = DispatchGroup()
    for s in searches {
      group.enter()
      s.start { response, error in
        if let response = response {
          items.append(contentsOf: response.mapItems)
        } else if let error = error,
                  (error as? MKError)?.code != .placemarkNotFound {  // = no results
          failures.append(error)
        }
        group.leave()
      }
    }
    group.notify(queue: .main) {
      _ = searches  // kept alive until every search answered
      if items.isEmpty, failures.count == searches.count, let first = failures.first {
        let throttled = (first as? MKError)?.code == .loadingThrottled
        result(FlutterError(
          code: throttled ? "THROTTLED" : "FAILED",
          message: first.localizedDescription, details: nil))
        return
      }
      result(Self.merge(items))
    }
  }

  /// One map per place; the same place found by two searches is kept once.
  private static func merge(_ items: [MKMapItem]) -> [[String: Any]] {
    var seen = Set<String>()
    var out: [[String: Any]] = []
    for item in items {
      let c = coordinate(of: item)
      var id = ""
      if #available(iOS 18.0, *) { id = item.identifier?.rawValue ?? "" }
      let name = item.name ?? ""
      let key = id.isEmpty
        ? "\(name)|\(Int(c.latitude * 2000))|\(Int(c.longitude * 2000))"
        : id
      guard !name.isEmpty, seen.insert(key).inserted else { continue }
      out.append([
        "id": id,
        "name": name,
        "lat": c.latitude,
        "lon": c.longitude,
        "category": Self.name(of: item.pointOfInterestCategory),
        "address": address(of: item),
      ])
    }
    return out
  }

  private static func coordinate(of item: MKMapItem) -> CLLocationCoordinate2D {
    if #available(iOS 26.0, *) { return item.location.coordinate }
    return item.placemark.coordinate
  }

  private static func address(of item: MKMapItem) -> String {
    if #available(iOS 26.0, *) {
      return item.address?.shortAddress
        ?? item.addressRepresentations?.fullAddress(includingRegion: false, singleLine: true)
        ?? ""
    }
    let p = item.placemark
    let street = [p.thoroughfare, p.subThoroughfare].compactMap { $0 }.joined(separator: " ")
    return [street.isEmpty ? nil : street, p.locality].compactMap { $0 }.joined(separator: ", ")
  }

  /// A city or address typed in the search field, for looking around
  /// somewhere else (a trip). nil when Apple Maps doesn't know it.
  private func findArea(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let query = args["query"] as? String, !query.isEmpty else { result(nil); return }
    let request = MKLocalSearch.Request()
    request.naturalLanguageQuery = query
    request.resultTypes = [.address, .pointOfInterest]
    if let lat = Self.number(args["lat"]), let lon = Self.number(args["lon"]) {
      // Prefers the Main Street near the phone over one far away.
      request.region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
        latitudinalMeters: 50_000, longitudinalMeters: 50_000)
    }
    let search = MKLocalSearch(request: request)
    search.start { response, error in
      _ = search
      guard let item = response?.mapItems.first else {
        if let error = error, (error as? MKError)?.code != .placemarkNotFound {
          result(FlutterError(code: "FAILED", message: error.localizedDescription, details: nil))
        } else {
          result(nil)
        }
        return
      }
      let c = Self.coordinate(of: item)
      result(["lat": c.latitude, "lon": c.longitude, "name": item.name ?? query])
    }
  }

  // MARK: - Apple Maps

  /// Opens the place in Apple Maps (photos, opening hours, ratings where
  /// Apple has them), with directions from here when asked. On iOS 18+ the
  /// saved Apple Maps place is looked up, so Maps shows the real place card.
  private func openInMaps(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let lat = Self.number(args["lat"]), let lon = Self.number(args["lon"]) else {
      result(FlutterError(code: "BAD_ARGS", message: nil, details: nil))
      return
    }
    let name = args["name"] as? String ?? ""
    let id = args["id"] as? String ?? ""
    let options: [String: Any]? = (args["directions"] as? Bool ?? false)
      ? [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault]
      : nil

    let open: (MKMapItem?) -> Void = { found in
      let item = found ?? Self.mapItem(lat: lat, lon: lon)
      if found == nil { item.name = name }
      result(item.openInMaps(launchOptions: options))
    }
    if #available(iOS 18.0, *), !id.isEmpty, let identifier = MKMapItem.Identifier(rawValue: id) {
      MKMapItemRequest(mapItemIdentifier: identifier).getMapItem { item, _ in
        DispatchQueue.main.async { open(item) }
      }
      return
    }
    open(nil)
  }

  private static func mapItem(lat: Double, lon: Double) -> MKMapItem {
    if #available(iOS 26.0, *) {
      return MKMapItem(location: CLLocation(latitude: lat, longitude: lon), address: nil)
    }
    return MKMapItem(placemark: MKPlacemark(
      coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon)))
  }
}

// MARK: - The map

final class PlacesMapFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func create(
    withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?
  ) -> FlutterPlatformView {
    PlacesMapView(
      frame: frame, viewId: viewId, args: args as? [String: Any] ?? [:], messenger: messenger)
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }
}

final class PlaceAnnotation: MKPointAnnotation {
  var key = ""
  var glyph = ""
}

/// Apple's map with one marker per place. Dart moves it ("setRegion"),
/// replaces the markers ("setPlaces") and selects one ("select"); the map
/// reports a tapped marker ("selected") and a pan or zoom by the user
/// ("moved", so Dart can offer "Search this area").
final class PlacesMapView: NSObject, FlutterPlatformView, MKMapViewDelegate {
  private let map: MKMapView
  private let channel: FlutterMethodChannel
  private var tint = UIColor.systemRed
  private var userMoving = false
  private var selecting = false

  init(frame: CGRect, viewId: Int64, args: [String: Any], messenger: FlutterBinaryMessenger) {
    map = MKMapView(frame: frame)
    channel = FlutterMethodChannel(
      name: "com.playground.tracker/places_map_\(viewId)", binaryMessenger: messenger)
    super.init()
    map.delegate = self
    // Only our markers: Apple's own icons would show most places twice.
    map.pointOfInterestFilter = .excludingAll
    map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: "place")
    setStyle(args)
    setRegion(args, animated: false)
    setPlaces(args)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      let a = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "setRegion": self.setRegion(a, animated: true)
      case "setPlaces": self.setPlaces(a)
      case "setStyle": self.setStyle(a)
      case "select": self.select(a["key"] as? String)
      default: result(FlutterMethodNotImplemented); return
      }
      result(nil)
    }
  }

  func view() -> UIView { map }

  private func setStyle(_ args: [String: Any]) {
    if let dark = args["dark"] as? Bool {
      map.overrideUserInterfaceStyle = dark ? .dark : .light
    }
    if let argb = (args["tint"] as? NSNumber)?.uint32Value {
      tint = UIColor(
        red: CGFloat((argb >> 16) & 0xFF) / 255,
        green: CGFloat((argb >> 8) & 0xFF) / 255,
        blue: CGFloat(argb & 0xFF) / 255,
        alpha: 1)
    }
    if let showUser = args["showUser"] as? Bool { map.showsUserLocation = showUser }
  }

  private func setRegion(_ args: [String: Any], animated: Bool) {
    guard let lat = (args["lat"] as? NSNumber)?.doubleValue,
          let lon = (args["lon"] as? NSNumber)?.doubleValue else { return }
    let radius = (args["radius"] as? NSNumber)?.doubleValue ?? 1500
    map.setRegion(
      MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
        latitudinalMeters: radius * 2, longitudinalMeters: radius * 2),
      animated: animated)
  }

  private func setPlaces(_ args: [String: Any]) {
    guard let places = args["places"] as? [[String: Any]] else { return }
    map.removeAnnotations(map.annotations.filter { $0 is PlaceAnnotation })
    let annotations: [PlaceAnnotation] = places.compactMap { p in
      guard let lat = (p["lat"] as? NSNumber)?.doubleValue,
            let lon = (p["lon"] as? NSNumber)?.doubleValue else { return nil }
      let a = PlaceAnnotation()
      a.key = p["key"] as? String ?? ""
      a.glyph = p["glyph"] as? String ?? ""
      a.title = p["name"] as? String
      a.coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
      return a
    }
    map.addAnnotations(annotations)
    select(args["selected"] as? String)
  }

  private func select(_ key: String?) {
    guard let key = key, !key.isEmpty else {
      map.selectedAnnotations.forEach { map.deselectAnnotation($0, animated: false) }
      return
    }
    guard let a = map.annotations.first(where: { ($0 as? PlaceAnnotation)?.key == key }) else {
      return
    }
    // Selected from the list: no "selected" back to Dart.
    selecting = true
    map.selectAnnotation(a, animated: true)
    selecting = false
    if !map.visibleMapRect.contains(MKMapPoint(a.coordinate)) {
      map.setCenter(a.coordinate, animated: true)
    }
  }

  func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
    if let cluster = annotation as? MKClusterAnnotation {
      let v = MKMarkerAnnotationView(annotation: cluster, reuseIdentifier: nil)
      v.markerTintColor = tint
      v.glyphText = "\(cluster.memberAnnotations.count)"
      return v
    }
    guard let a = annotation as? PlaceAnnotation else { return nil }  // the blue dot
    let v = mapView.dequeueReusableAnnotationView(withIdentifier: "place", for: a)
    if let marker = v as? MKMarkerAnnotationView {
      marker.markerTintColor = tint
      marker.glyphImage = a.glyph.isEmpty ? nil : UIImage(systemName: a.glyph)
      marker.titleVisibility = .adaptive
      marker.clusteringIdentifier = "place"
    }
    return v
  }

  func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
    if let cluster = view.annotation as? MKClusterAnnotation {
      // A bunch of markers: zoom in until they come apart.
      mapView.deselectAnnotation(cluster, animated: false)
      mapView.showAnnotations(cluster.memberAnnotations, animated: true)
      return
    }
    guard !selecting, let a = view.annotation as? PlaceAnnotation else { return }
    channel.invokeMethod("selected", arguments: a.key)
  }

  func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
    // A finger on the map, not setRegion from Dart.
    userMoving = mapView.subviews.first?.gestureRecognizers?.contains {
      $0.state == .began || $0.state == .changed || $0.state == .ended
    } ?? false
  }

  func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
    guard userMoving else { return }
    userMoving = false
    let r = mapView.region
    channel.invokeMethod("moved", arguments: [
      "lat": r.center.latitude,
      "lon": r.center.longitude,
      // Half the shorter side, in metres (1° of latitude ≈ 111 km).
      "radius": min(r.span.latitudeDelta,
                    r.span.longitudeDelta * cos(r.center.latitude * .pi / 180)) * 111_000 / 2,
    ])
  }
}
