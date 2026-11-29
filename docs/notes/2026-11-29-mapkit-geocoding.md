## 2026-11-29, MapKit geocoding (#572)

Moved `SystemLocationProvider.geocode` and `reverseGeocode` in
`packages/device/swift/Sources/DeviceBridge/Location.swift` off deprecated
`CLGeocoder` / `CLPlacemark` onto MapKit's macOS 26 / iOS 26 geocoding APIs
(`MKGeocodingRequest` and `MKReverseGeocodingRequest`).

What changed and what we learned:

- **Requests and cancellation**: Both `MKGeocodingRequest(addressString:)` and
  `MKReverseGeocodingRequest(location:)` have failable initializers (returning
  `nil` for an empty address string or invalid coordinates), which now answer
  `[]` immediately without leaving an entry in `inFlight`. Active requests are
  wrapped in an internal `GeocodingCall` so `geocode` and `reverseGeocode`
  share one lifecycle path: removing the `inFlight` entry on completion or
  cancel guarantees `cancel()` is idempotent, cancels the underlying MapKit
  request, and drops any late callback.
- **Mapping `MKMapItem` to `GeoPlace` without deprecated `placemark`**:
  MapKit's iOS 26 / macOS 26 `MKMapItem` exposes `location`, `address`, and
  `addressRepresentations` instead of structured placemark fields.
  `MKAddressRepresentations.regionName` and `region?.identifier` carry the
  country name and ISO country code (not state/province), while `cityName`
  falls back to the state or country name with an empty
  `cityWithContext(.short)` for state-only and country-only results (such as
  `"Oregon"` or `"United States"`), unlike city-states (`"Singapore"`), which
  keep a non-empty `cityWithContext(.short)`. `SystemLocationProvider.place`
  uses `NSDataDetector` on the formatted address for `street`, `region`
  (state), `postalCode`, and fallback `city`/`country`, falling back to
  `cityWithContext(.short)` for state/province on city-only results, and
  validates coordinates with `CLLocationCoordinate2DIsValid`.
- **Errors**: `MKError.placemarkNotFound` maps to `[]` (alongside
  `CLError.geocodeFoundNoResult` / `.geocodeFoundPartialResult` if bridged),
  while `MKError.loadingThrottled`, `MKError.serverFailure`, network errors,
  and other failures map to `DeviceCallError("failed", ...)`.
- **Linking and docs**: Importing `MapKit` auto-links cleanly across SwiftPM,
  macOS, and iOS Simulator targets with no `Package.swift` or
  `apple/project.yml` changes needed. Updated
  [packages/device/docs/protocol.md](../../packages/device/docs/protocol.md) to
  replace the `CLGeocoder` note with MapKit.
