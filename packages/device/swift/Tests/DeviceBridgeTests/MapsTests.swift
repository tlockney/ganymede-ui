import CoreLocation
@testable import DeviceBridge
import MapKit
import XCTest

/// An in-memory MapsProvider so bridge tests exercise argument validation,
/// serialization, and cancellation without hitting Apple's routing servers.
@MainActor
private final class FakeMaps: MapsProvider {
    struct SearchCall: Equatable {
        let query: String
        let near: MapSearchRegion?
        let limit: Int
    }

    struct DirectionsCall: Equatable {
        let from: MapCoordinate
        let to: MapCoordinate
        let transport: MapTransport
        let alternatives: Bool
    }

    struct TravelTimeCall: Equatable {
        let from: MapCoordinate
        let to: MapCoordinate
        let transport: MapTransport
    }

    var searchResult: Result<[MapPlace], DeviceCallError>? = .success([])
    var directionsResult: Result<[MapRoute], DeviceCallError>? = .success([])
    var travelTimeResult: Result<MapTravelTime, DeviceCallError>? = .success(
        MapTravelTime(expectedTravelTimeSeconds: 600, distanceMeters: 5000, transport: .driving)
    )

    var searches: [SearchCall] = []
    var directionsCalls: [DirectionsCall] = []
    var travelTimeCalls: [TravelTimeCall] = []
    var cancels = 0

    func search(
        query: String,
        near: MapSearchRegion?,
        limit: Int,
        done: @escaping @MainActor (Result<[MapPlace], DeviceCallError>) -> Void
    ) -> () -> Void {
        searches.append(SearchCall(query: query, near: near, limit: limit))
        if let searchResult { done(searchResult) }
        return { [weak self] in self?.cancels += 1 }
    }

    func directions(
        from: MapCoordinate,
        to: MapCoordinate,
        transport: MapTransport,
        alternatives: Bool,
        done: @escaping @MainActor (Result<[MapRoute], DeviceCallError>) -> Void
    ) -> () -> Void {
        directionsCalls.append(DirectionsCall(from: from, to: to, transport: transport, alternatives: alternatives))
        if let directionsResult { done(directionsResult) }
        return { [weak self] in self?.cancels += 1 }
    }

    func travelTime(
        from: MapCoordinate,
        to: MapCoordinate,
        transport: MapTransport,
        done: @escaping @MainActor (Result<MapTravelTime, DeviceCallError>) -> Void
    ) -> () -> Void {
        travelTimeCalls.append(TravelTimeCall(from: from, to: to, transport: transport))
        if let travelTimeResult { done(travelTimeResult) }
        return { [weak self] in self?.cancels += 1 }
    }
}

@MainActor
final class MapsTests: XCTestCase {
    private var nextID = 0

    private let portland: [String: Any] = ["latitude": 45.5231, "longitude": -122.6765]
    private let airport: [String: Any] = ["latitude": 45.5898, "longitude": -122.5951]

    private func makeBridge(_ provider: MapsProvider) -> DeviceBridge {
        let bridge = DeviceBridge(clipboard: nil, ledger: PermissionLedger(store: MemoryLedgerStore()), appVersion: "")
        bridge.addMaps(provider)
        return bridge
    }

    private func call(_ bridge: DeviceBridge, _ method: String, _ params: [String: Any] = [:], owner: Int = 1, id: Int? = nil) -> [String: Any]? {
        nextID += 1
        var answer: [String: Any]?
        bridge.respond(to: ["id": id ?? nextID, "owner": owner, "method": method, "params": params]) { answer = $0 }
        return answer
    }

    private func errorCode(_ reply: [String: Any]?) -> String? {
        (reply?["error"] as? [String: Any])?["code"] as? String
    }

    // MARK: Capabilities, headless, and remote isolation

    func testHelloListsMapsAndRemoteExcludesIt() throws {
        let provider = FakeMaps()
        let bridge = makeBridge(provider)
        for method in ["maps.search", "maps.directions", "maps.travelTime"] {
            XCTAssertTrue(bridge.capabilities.contains(method), method)
        }

        let bare = DeviceBridge(clipboard: nil, ledger: PermissionLedger(store: MemoryLedgerStore()), appVersion: "")
        XCTAssertFalse(bare.capabilities.contains { $0.hasPrefix("maps.") })

        var remoteHello: [String: Any]?
        bridge.respondRemote(to: ["owner": 1, "method": "hello", "params": [:]]) { remoteHello = $0 }
        let remoteCaps = try XCTUnwrap((remoteHello?["result"] as? [String: Any])?["capabilities"] as? [String])
        XCTAssertFalse(remoteCaps.contains { $0.hasPrefix("maps.") })

        for method in ["maps.search", "maps.directions", "maps.travelTime"] {
            var reply: [String: Any]?
            bridge.respondRemote(to: ["id": 1, "owner": 1, "method": method, "params": [:]]) { reply = $0 }
            XCTAssertEqual(errorCode(reply), "unavailable", method)
        }
    }

    func testWorksWithoutNotebookPermissionOrWindowInHeadlessRun() throws {
        let provider = FakeMaps()
        provider.searchResult = .success([MapPlace(name: "Powell's", latitude: 45.5231, longitude: -122.6813)])
        let bridge = makeBridge(provider)
        // No notebook set, no ledger prompter, headless engine.
        let engine = bridge.engineDevice(headless: true)
        XCTAssertTrue(engine.allows("maps.search"))
        XCTAssertTrue(engine.allows("maps.directions"))
        XCTAssertTrue(engine.allows("maps.travelTime"))

        let requestData = try JSONSerialization.data(withJSONObject: [
            "id": 1, "method": "maps.search", "params": ["query": "Powell's"],
        ])
        let requestText = String(decoding: requestData, as: UTF8.self)
        var rawReply: String?
        engine.respond(to: requestText) { rawReply = $0 }
        let replyText = try XCTUnwrap(rawReply)
        let replyJSON = try JSONSerialization.jsonObject(with: Data(replyText.utf8)) as? [String: Any]
        let places = try XCTUnwrap(replyJSON?["result"] as? [[String: Any]])
        XCTAssertEqual(places.count, 1)
        XCTAssertEqual(places[0]["name"] as? String, "Powell's")
    }

    // MARK: maps.search

    func testSearchSendsArgumentsAndSerializesPlaces() throws {
        let provider = FakeMaps()
        provider.searchResult = .success([
            MapPlace(
                name: "Heart Coffee",
                latitude: 45.5229,
                longitude: -122.6587,
                address: "2211 E Burnside St, Portland, OR 97214",
                phone: "+1-503-206-6602",
                url: "https://heartroasters.com",
                category: MKPointOfInterestCategory.cafe.rawValue
            ),
            MapPlace(name: "", latitude: 45.52, longitude: -122.67, address: ""),
        ])
        let bridge = makeBridge(provider)

        let reply = call(bridge, "maps.search", [
            "query": "  coffee  ",
            "near": ["latitude": 45.5231, "longitude": -122.6765, "radiusMeters": 2500],
            "limit": 10,
        ])
        let found = try XCTUnwrap(reply?["result"] as? [[String: Any]])
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0]["name"] as? String, "Heart Coffee")
        XCTAssertEqual(found[0]["latitude"] as? Double, 45.5229)
        XCTAssertEqual(found[0]["longitude"] as? Double, -122.6587)
        XCTAssertEqual(found[0]["address"] as? String, "2211 E Burnside St, Portland, OR 97214")
        XCTAssertEqual(found[0]["phone"] as? String, "+1-503-206-6602")
        XCTAssertEqual(found[0]["url"] as? String, "https://heartroasters.com")
        XCTAssertEqual(found[0]["category"] as? String, MKPointOfInterestCategory.cafe.rawValue)
        XCTAssertNil(found[1]["name"], "empty strings are omitted")
        XCTAssertNil(found[1]["address"], "empty strings are omitted")

        // Defaults and radius cap.
        _ = call(bridge, "maps.search", ["query": "park"])
        _ = call(bridge, "maps.search", ["query": "tea", "near": ["latitude": 45.5, "longitude": -122.6]])
        _ = call(bridge, "maps.search", [
            "query": "coast",
            "near": ["latitude": 45.5, "longitude": -122.6, "radiusMeters": 9_000_000],
        ])

        XCTAssertEqual(provider.searches, [
            FakeMaps.SearchCall(
                query: "coffee",
                near: MapSearchRegion(latitude: 45.5231, longitude: -122.6765, radiusMeters: 2500),
                limit: 10
            ),
            FakeMaps.SearchCall(query: "park", near: nil, limit: SystemMapsProvider.defaultSearchLimit),
            FakeMaps.SearchCall(
                query: "tea",
                near: MapSearchRegion(latitude: 45.5, longitude: -122.6, radiusMeters: SystemMapsProvider.defaultSearchRadiusMeters),
                limit: SystemMapsProvider.defaultSearchLimit
            ),
            FakeMaps.SearchCall(
                query: "coast",
                near: MapSearchRegion(latitude: 45.5, longitude: -122.6, radiusMeters: SystemMapsProvider.maxSearchRadiusMeters),
                limit: SystemMapsProvider.defaultSearchLimit
            ),
        ])
    }

    func testSearchRejectsInvalidArguments() {
        let provider = FakeMaps()
        let bridge = makeBridge(provider)
        let badPayloads: [[String: Any]] = [
            [:],
            ["query": ""],
            ["query": "   \n\t  "],
            ["query": 123],
            ["query": "coffee", "near": "bad"],
            ["query": "coffee", "near": ["latitude": 91, "longitude": 0]],
            ["query": "coffee", "near": ["latitude": -90.1, "longitude": 0]],
            ["query": "coffee", "near": ["latitude": 0, "longitude": 181]],
            ["query": "coffee", "near": ["latitude": Double.nan, "longitude": 0]],
            ["query": "coffee", "near": ["latitude": 0, "longitude": Double.infinity]],
            ["query": "coffee", "near": ["latitude": true, "longitude": 0]],
            ["query": "coffee", "near": ["latitude": 0, "longitude": 0, "radiusMeters": 0]],
            ["query": "coffee", "near": ["latitude": 0, "longitude": 0, "radiusMeters": -50]],
            ["query": "coffee", "near": ["latitude": 0, "longitude": 0, "radiusMeters": Double.nan]],
            ["query": "coffee", "near": ["latitude": 0, "longitude": 0, "radiusMeters": Double.infinity]],
            ["query": "coffee", "near": ["latitude": 0, "longitude": 0, "radiusMeters": true]],
            ["query": "coffee", "limit": 0],
            ["query": "coffee", "limit": -2],
            ["query": "coffee", "limit": 51],
            ["query": "coffee", "limit": 2.5],
            ["query": "coffee", "limit": Double.nan],
            ["query": "coffee", "limit": Double.infinity],
            ["query": "coffee", "limit": "10"],
            ["query": "coffee", "limit": true],
        ]
        for payload in badPayloads {
            XCTAssertEqual(errorCode(call(bridge, "maps.search", payload)), "failed", "\(payload)")
        }
        XCTAssertTrue(provider.searches.isEmpty)
    }

    // MARK: maps.directions

    func testDirectionsSendsArgumentsAndSerializesRoutes() throws {
        let provider = FakeMaps()
        provider.directionsResult = .success([
            MapRoute(
                name: "I-84 E",
                distanceMeters: 14_200,
                expectedTravelTimeSeconds: 1_080,
                transport: .driving,
                advisories: ["Toll road"],
                steps: [
                    MapRouteStep(instructions: "Head east", distanceMeters: 500),
                    MapRouteStep(instructions: "Merge onto I-84 E", distanceMeters: 13_700),
                ]
            ),
        ])
        let bridge = makeBridge(provider)

        let reply = call(bridge, "maps.directions", [
            "from": portland, "to": airport, "transport": "walking", "alternatives": true,
        ])
        let routes = try XCTUnwrap(reply?["result"] as? [[String: Any]])
        XCTAssertEqual(routes.count, 1)
        XCTAssertEqual(routes[0]["name"] as? String, "I-84 E")
        XCTAssertEqual(routes[0]["distanceMeters"] as? Double, 14_200)
        XCTAssertEqual(routes[0]["expectedTravelTimeSeconds"] as? Double, 1_080)
        XCTAssertEqual(routes[0]["transport"] as? String, "driving")
        XCTAssertEqual(routes[0]["advisories"] as? [String], ["Toll road"])
        let steps = try XCTUnwrap(routes[0]["steps"] as? [[String: Any]])
        XCTAssertEqual(steps.count, 2)
        XCTAssertEqual(steps[0]["instructions"] as? String, "Head east")
        XCTAssertEqual(steps[0]["distanceMeters"] as? Double, 500)

        _ = call(bridge, "maps.directions", ["from": portland, "to": airport])
        XCTAssertEqual(provider.directionsCalls, [
            FakeMaps.DirectionsCall(
                from: MapCoordinate(latitude: 45.5231, longitude: -122.6765),
                to: MapCoordinate(latitude: 45.5898, longitude: -122.5951),
                transport: .walking,
                alternatives: true
            ),
            FakeMaps.DirectionsCall(
                from: MapCoordinate(latitude: 45.5231, longitude: -122.6765),
                to: MapCoordinate(latitude: 45.5898, longitude: -122.5951),
                transport: .driving,
                alternatives: false
            ),
        ])
    }

    func testDirectionsRejectsInvalidArguments() {
        let provider = FakeMaps()
        let bridge = makeBridge(provider)
        let badPayloads: [[String: Any]] = [
            [:],
            ["from": portland],
            ["to": airport],
            ["from": ["latitude": 91, "longitude": 0], "to": airport],
            ["from": portland, "to": ["latitude": 0, "longitude": -181]],
            ["from": ["latitude": Double.nan, "longitude": 0], "to": airport],
            ["from": portland, "to": ["latitude": 0, "longitude": Double.infinity]],
            ["from": ["latitude": true, "longitude": 0], "to": airport],
            ["from": portland, "to": airport, "transport": "cycling"],
            ["from": portland, "to": airport, "transport": ""],
            ["from": portland, "to": airport, "transport": 1],
            ["from": portland, "to": airport, "alternatives": 1],
            ["from": portland, "to": airport, "alternatives": "true"],
        ]
        for payload in badPayloads {
            XCTAssertEqual(errorCode(call(bridge, "maps.directions", payload)), "failed", "\(payload)")
        }
        XCTAssertTrue(provider.directionsCalls.isEmpty)
    }

    // MARK: maps.travelTime

    func testTravelTimeSendsArgumentsAndSerializesETA() throws {
        let provider = FakeMaps()
        let arrival = Date(timeIntervalSince1970: 1_800_000_000)
        provider.travelTimeResult = .success(
            MapTravelTime(
                expectedTravelTimeSeconds: 1_840,
                distanceMeters: 15_100,
                expectedArrivalDate: arrival,
                transport: .transit
            )
        )
        let bridge = makeBridge(provider)

        let reply = call(bridge, "maps.travelTime", [
            "from": portland, "to": airport, "transport": "transit",
        ])
        let eta = try XCTUnwrap(reply?["result"] as? [String: Any])
        XCTAssertEqual(eta["expectedTravelTimeSeconds"] as? Double, 1_840)
        XCTAssertEqual(eta["distanceMeters"] as? Double, 15_100)
        XCTAssertEqual(eta["transport"] as? String, "transit")
        XCTAssertEqual(eta["expectedArrivalDate"] as? String, Dialog.formatDate(arrival))

        provider.travelTimeResult = .success(
            MapTravelTime(expectedTravelTimeSeconds: 900, distanceMeters: 14_000, expectedArrivalDate: nil, transport: .driving)
        )
        let withoutArrival = try XCTUnwrap(call(bridge, "maps.travelTime", ["from": portland, "to": airport])?["result"] as? [String: Any])
        XCTAssertNil(withoutArrival["expectedArrivalDate"])
        XCTAssertEqual(provider.travelTimeCalls.map(\.transport), [.transit, .driving])
    }

    func testTravelTimeRejectsInvalidArguments() {
        let provider = FakeMaps()
        let bridge = makeBridge(provider)
        let badPayloads: [[String: Any]] = [
            [:],
            ["from": portland],
            ["from": ["latitude": -91, "longitude": 0], "to": airport],
            ["from": portland, "to": ["latitude": 0, "longitude": Double.nan]],
            ["from": portland, "to": airport, "transport": "helicopter"],
            ["from": portland, "to": airport, "transport": false],
        ]
        for payload in badPayloads {
            XCTAssertEqual(errorCode(call(bridge, "maps.travelTime", payload)), "failed", "\(payload)")
        }
        XCTAssertTrue(provider.travelTimeCalls.isEmpty)
    }

    // MARK: Cancellation through DeviceBridge

    func testCancellingBridgeCallsStopsProvider() {
        let provider = FakeMaps()
        provider.searchResult = nil
        provider.directionsResult = nil
        provider.travelTimeResult = nil
        let bridge = makeBridge(provider)

        var searchReply: [String: Any]?
        bridge.respond(to: ["id": 10, "owner": 1, "method": "maps.search", "params": ["query": "coffee"]]) { searchReply = $0 }
        XCTAssertNil(searchReply)
        _ = bridge.handle(["id": 10, "cancel": true])
        XCTAssertEqual(errorCode(searchReply), "cancelled")

        var dirReply: [String: Any]?
        bridge.respond(to: ["id": 11, "owner": 1, "method": "maps.directions", "params": ["from": portland, "to": airport]]) { dirReply = $0 }
        XCTAssertNil(dirReply)
        _ = bridge.handle(["id": 11, "cancel": true])
        XCTAssertEqual(errorCode(dirReply), "cancelled")

        var etaReply: [String: Any]?
        bridge.respond(to: ["id": 12, "owner": 1, "method": "maps.travelTime", "params": ["from": portland, "to": airport]]) { etaReply = $0 }
        XCTAssertNil(etaReply)
        _ = bridge.handle(["id": 12, "cancel": true])
        XCTAssertEqual(errorCode(etaReply), "cancelled")

        XCTAssertEqual(provider.cancels, 3)
    }

    // MARK: MapKit mapping & error handling

    func testMKMapItemMappingUsesNonDeprecatedProperties() throws {
        let location = CLLocation(latitude: 37.3346, longitude: -122.0090)
        let address = MKAddress(fullAddress: "1 Apple Park Way, Cupertino, CA 95014", shortAddress: "1 Apple Park Way")
        let item = MKMapItem(location: location, address: address)
        item.name = "Apple Park"
        item.phoneNumber = "+1 (408) 996-1010"
        item.url = URL(string: "https://www.apple.com")
        item.pointOfInterestCategory = .cafe

        let place = try XCTUnwrap(SystemMapsProvider.mapPlace(item))
        XCTAssertEqual(place.name, "Apple Park")
        XCTAssertEqual(place.latitude, 37.3346, accuracy: 1e-6)
        XCTAssertEqual(place.longitude, -122.0090, accuracy: 1e-6)
        XCTAssertEqual(place.address, "1 Apple Park Way, Cupertino, CA 95014")
        XCTAssertEqual(place.phone, "+1 (408) 996-1010")
        XCTAssertEqual(place.url, "https://www.apple.com")
        XCTAssertEqual(place.category, MKPointOfInterestCategory.cafe.rawValue)

        // Minimal item with no address/phone/url/category.
        let bare = MKMapItem(location: CLLocation(latitude: 45.5, longitude: -122.6), address: nil)
        let barePlace = try XCTUnwrap(SystemMapsProvider.mapPlace(bare))
        XCTAssertEqual(barePlace.latitude, 45.5, accuracy: 1e-6)
        XCTAssertEqual(barePlace.longitude, -122.6, accuracy: 1e-6)
        XCTAssertNil(barePlace.address)
        XCTAssertNil(barePlace.phone)
        XCTAssertNil(barePlace.url)
        XCTAssertNil(barePlace.category)

        // Invalid coordinate is dropped.
        let invalid = MKMapItem(location: CLLocation(latitude: Double.nan, longitude: 0), address: nil)
        XCTAssertNil(SystemMapsProvider.mapPlace(invalid))
    }

    func testTransportMapping() {
        XCTAssertEqual(MapTransport.driving.mkTransportType, .automobile)
        XCTAssertEqual(MapTransport.walking.mkTransportType, .walking)
        XCTAssertEqual(MapTransport.transit.mkTransportType, .transit)

        XCTAssertEqual(MapTransport.from(.automobile, fallback: .walking), .driving)
        XCTAssertEqual(MapTransport.from(.walking, fallback: .driving), .walking)
        XCTAssertEqual(MapTransport.from(.transit, fallback: .driving), .transit)
        XCTAssertEqual(MapTransport.from(.any, fallback: .walking), .walking)
        XCTAssertEqual(MapTransport.from([], fallback: .transit), .transit)
        XCTAssertEqual(MapTransport.from(.cycling, fallback: .driving), .driving)
        XCTAssertEqual(MapTransport.from([.automobile, .walking], fallback: .transit), .transit)
    }

    func testSearchAndDirectionsErrorMapping() {
        let item1 = MKMapItem(location: CLLocation(latitude: 45.5, longitude: -122.6), address: nil)
        item1.name = "First"
        let item2 = MKMapItem(location: CLLocation(latitude: 45.6, longitude: -122.7), address: nil)
        item2.name = "Second"

        // Limit slicing.
        switch SystemMapsProvider.searchResult(items: [item1, item2], error: nil, limit: 1) {
        case let .success(places):
            XCTAssertEqual(places.map(\.name), ["First"])
        case let .failure(error):
            XCTFail("unexpected failure: \(error)")
        }

        // MKError.placemarkNotFound maps to [] (both with nil and empty items).
        for items in [nil, []] as [[MKMapItem]?] {
            switch SystemMapsProvider.searchResult(items: items, error: MKError(.placemarkNotFound), limit: 25) {
            case let .success(places):
                XCTAssertEqual(places, [])
            case let .failure(error):
                XCTFail("placemarkNotFound should return [], got \(error)")
            }
        }

        // Empty items paired with a real error MUST surface as failure, never [].
        for error in [
            MKError(.loadingThrottled) as Error,
            MKError(.serverFailure) as Error,
            MKError(.decodingFailed) as Error,
            URLError(.notConnectedToInternet) as Error,
        ] {
            switch SystemMapsProvider.searchResult(items: [], error: error, limit: 25) {
            case .success:
                XCTFail("items: [] with \(error) must fail")
            case let .failure(callError):
                XCTAssertEqual(callError.code, "failed")
            }
        }

        // Directions: directionsNotFound and network errors fail cleanly; empty routes without error -> [].
        switch SystemMapsProvider.directionsResult(routes: [], error: nil) {
        case let .success(routes):
            XCTAssertEqual(routes, [])
        case let .failure(error):
            XCTFail("unexpected failure: \(error)")
        }
        switch SystemMapsProvider.directionsResult(routes: nil, error: MKError(.directionsNotFound)) {
        case .success:
            XCTFail("directionsNotFound must fail")
        case let .failure(error):
            XCTAssertEqual(error.code, "failed")
            XCTAssertTrue(error.message.contains("no route found"))
        }

        // TravelTime: directionsNotFound and nil response fail cleanly.
        switch SystemMapsProvider.travelTimeResult(travelTime: nil, error: MKError(.directionsNotFound)) {
        case .success:
            XCTFail("directionsNotFound must fail")
        case let .failure(error):
            XCTAssertEqual(error.code, "failed")
        }
        switch SystemMapsProvider.travelTimeResult(travelTime: nil, error: nil) {
        case .success:
            XCTFail("nil ETA response must fail")
        case let .failure(error):
            XCTAssertEqual(error.code, "failed")
        }
    }

    func testRequestBuilders() {
        let globalReq = SystemMapsProvider.searchRequest(query: "Eiffel Tower", near: nil)
        XCTAssertEqual(globalReq.naturalLanguageQuery, "Eiffel Tower")

        let nearReq = SystemMapsProvider.searchRequest(
            query: "coffee",
            near: MapSearchRegion(latitude: 45.5231, longitude: -122.6765, radiusMeters: 2_000)
        )
        XCTAssertEqual(nearReq.naturalLanguageQuery, "coffee")
        XCTAssertEqual(nearReq.region.center.latitude, 45.5231, accuracy: 1e-6)
        XCTAssertEqual(nearReq.region.center.longitude, -122.6765, accuracy: 1e-6)
        XCTAssertGreaterThan(nearReq.region.span.latitudeDelta, 0)

        let dirReq = SystemMapsProvider.directionsRequest(
            from: MapCoordinate(latitude: 45.5231, longitude: -122.6765),
            to: MapCoordinate(latitude: 45.5898, longitude: -122.5951),
            transport: .walking,
            alternatives: true
        )
        XCTAssertEqual(dirReq.source?.location.coordinate.latitude ?? 0, 45.5231, accuracy: 1e-6)
        XCTAssertEqual(dirReq.destination?.location.coordinate.longitude ?? 0, -122.5951, accuracy: 1e-6)
        XCTAssertEqual(dirReq.transportType, .walking)
        XCTAssertTrue(dirReq.requestsAlternateRoutes)
    }

    // MARK: SystemMapsProvider flight concurrency & Gap 121 safety

    func testFlightCancellationABASafetyIdempotenceAndPostDeinitCancel() {
        var searchCompletions: [@MainActor (Result<[MapPlace], DeviceCallError>) -> Void] = []
        var searchCancels = 0
        var dirCompletions: [@MainActor (Result<[MapRoute], DeviceCallError>) -> Void] = []
        var dirCancels = 0

        var provider: SystemMapsProvider? = SystemMapsProvider(
            runSearch: { _, _, finish in
                searchCompletions.append(finish)
                return { searchCancels += 1 }
            },
            runDirections: { _, _, finish in
                dirCompletions.append(finish)
                return { dirCancels += 1 }
            },
            runTravelTime: { _, _, _ in {} }
        )

        // Start flight 1 and flight 2 concurrently.
        var results1: [Result<[MapPlace], DeviceCallError>] = []
        let cancel1 = provider!.search(query: "one", near: nil, limit: 5) { results1.append($0) }
        var results2: [Result<[MapPlace], DeviceCallError>] = []
        let cancel2 = provider!.search(query: "two", near: nil, limit: 5) { results2.append($0) }
        XCTAssertEqual(provider?.inFlightCount, 2)

        // Cancel flight 1 twice (must be idempotent: underlying cancel runs once).
        cancel1()
        cancel1()
        XCTAssertEqual(searchCancels, 1)
        XCTAssertEqual(provider?.inFlightCount, 1)

        // Late callbacks for flight 1 must neither fire done nor evict flight 2.
        searchCompletions[0](.success([MapPlace(name: "Stale", latitude: 1, longitude: 2)]))
        searchCompletions[0](.failure(DeviceCallError("failed", "late error")))
        XCTAssertTrue(results1.isEmpty)
        XCTAssertEqual(provider?.inFlightCount, 1)

        // Complete flight 2 twice: done fires once; cancel after settle is a no-op.
        let expected = [MapPlace(name: "Fresh", latitude: 3, longitude: 4)]
        searchCompletions[1](.success(expected))
        searchCompletions[1](.success([]))
        XCTAssertEqual(results2.count, 1)
        if case let .success(places) = results2.first {
            XCTAssertEqual(places, expected)
        } else {
            XCTFail("expected success for flight 2")
        }
        XCTAssertEqual(provider?.inFlightCount, 0)
        cancel2()
        XCTAssertEqual(searchCancels, 1, "cancel after completion must not cancel underlying request")

        // Post-deinit cancellation: dropping SystemMapsProvider must still cancel the
        // underlying MKDirections request when cancel() runs, and suppress late callbacks.
        var results3: [Result<[MapRoute], DeviceCallError>] = []
        let cancel3 = provider!.directions(
            from: MapCoordinate(latitude: 1, longitude: 2),
            to: MapCoordinate(latitude: 3, longitude: 4),
            transport: .driving,
            alternatives: false
        ) { results3.append($0) }
        XCTAssertEqual(provider?.inFlightCount, 1)

        provider = nil
        cancel3()
        cancel3()
        XCTAssertEqual(dirCancels, 1, "cancel must stop underlying request even after provider deinit")
        dirCompletions[0](.success([]))
        XCTAssertTrue(results3.isEmpty, "late callback after post-deinit cancel must not fire")
    }

    func testSynchronousCompletionDoesNotRetainOrRunCancel() {
        var underlyingCancels = 0
        let provider = SystemMapsProvider(
            runSearch: { _, _, finish in
                finish(.success([MapPlace(name: "Sync", latitude: 10, longitude: 20)]))
                return { underlyingCancels += 1 }
            },
            runDirections: { _, _, _ in {} },
            runTravelTime: { _, _, _ in {} }
        )

        var received: [[MapPlace]] = []
        let cancel = provider.search(query: "sync", near: nil, limit: 5) { result in
            if case let .success(places) = result { received.append(places) }
        }
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(provider.inFlightCount, 0)
        cancel()
        XCTAssertEqual(underlyingCancels, 0)
    }
}
