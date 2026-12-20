import Foundation
import MapKit

// MARK: - Map data
//
// Infrastructure features are loaded from Supabase at runtime
// (see AppState.fetchInfraFeatures). This enum keeps an empty fallback
// so the UI renders nothing rather than wrong-city placeholder data
// if the network is unavailable on first launch.

enum MapData {
    static let infraFeatures: [BikeInfraFeature] = []
    static let initialPOIs: [POI] = []
}
