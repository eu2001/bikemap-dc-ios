import SwiftUI
import CoreLocation
import Combine

// MARK: - Alertas no caminho (while recording a ride / following a planned route)
//
// - within 25 m of a "Via proibida" infra line → red banner + haptic
//   (at most once per 60 s per spot)
// - within 40 m of an active road issue → orange banner (once per issue)

@MainActor
final class RideAlertMonitor: ObservableObject {
    static let shared = RideAlertMonitor()

    struct Banner: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let prohibited: Bool
    }

    @Published private(set) var banner: Banner?
    weak var appState: AppState?

    private var spotLastAlert: [String: Date] = [:]
    private var issuesAlerted: Set<UUID> = []
    private var hideTask: Task<Void, Never>?

    private let prohibitedRadius: Double = 25
    private let issueRadius: Double = 40
    private let spotCooldown: TimeInterval = 60

    /// Called by RideRecorder for each accepted GPS fix.
    func check(_ c: CLLocationCoordinate2D) {
        // Pontos críticos (CriticalPoints.swift): warn only, once per point per 30 min.
        CriticalPointAlerts.shared.check(c)
        guard let appState else { return }

        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        for issue in appState.roadIssues where !issuesAlerted.contains(issue.id) {
            guard issue.expires_at > Date() else { continue }
            let d = here.distance(from: CLLocation(latitude: issue.lat, longitude: issue.lng))
            if d <= issueRadius {
                issuesAlerted.insert(issue.id)
                show(Banner(text: L("⚠️ \(issue.kindValue.label) ahead", "⚠️ \(issue.kindValue.label) más adelante"), prohibited: false))
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                VoiceAlerts.shared.say(L("Heads up: \(issue.kindValue.label) ahead.", "Atención: \(issue.kindValue.label) más adelante."))
                return
            }
        }
    }

    /// A new ride starts: road issues can warn again.
    func reset() {
        issuesAlerted = []
        spotLastAlert = [:]
        dismiss()
    }

    /// Orange banner for a critical point (CriticalPoints.swift).
    func showCritical(_ text: String) {
        show(Banner(text: text, prohibited: false))
    }

    func dismiss() {
        hideTask?.cancel()
        withAnimation { banner = nil }
    }

    private func show(_ b: Banner) {
        withAnimation(.spring(response: 0.35)) { banner = b }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    /// Index of the first segment of `line` within `radius` meters of `p`.
    private func nearSegment(_ p: CLLocationCoordinate2D, _ line: [CLLocationCoordinate2D],
                             within radius: Double) -> Int? {
        guard !line.isEmpty else { return nil }
        // Local flat projection around p (fine for a few km).
        let mPerLat = 111_320.0
        let mPerLng = 111_320.0 * cos(p.latitude * .pi / 180)
        func xy(_ c: CLLocationCoordinate2D) -> (Double, Double) {
            ((c.longitude - p.longitude) * mPerLng, (c.latitude - p.latitude) * mPerLat)
        }
        if line.count == 1 {
            let (x, y) = xy(line[0])
            return (x * x + y * y).squareRoot() <= radius ? 0 : nil
        }
        for i in 0..<(line.count - 1) {
            let (ax, ay) = xy(line[i]), (bx, by) = xy(line[i + 1])
            // Quick reject: both ends far on the same side.
            if (ax > radius && bx > radius) || (ax < -radius && bx < -radius)
                || (ay > radius && by > radius) || (ay < -radius && by < -radius) { continue }
            let dx = bx - ax, dy = by - ay
            let len2 = dx * dx + dy * dy
            var t = len2 > 0 ? -(ax * dx + ay * dy) / len2 : 0
            t = max(0, min(1, t))
            let cx = ax + t * dx, cy = ay + t * dy
            if (cx * cx + cy * cy).squareRoot() <= radius { return i }
        }
        return nil
    }
}

/// Red / orange banner shown at the top while recording.
struct RideAlertBanner: View {
    @ObservedObject private var monitor = RideAlertMonitor.shared

    var body: some View {
        VStack {
            if let b = monitor.banner {
                Button { monitor.dismiss() } label: {
                    Text(b.text)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                        .background(b.prohibited ? Color.red : Color.orange,
                                    in: RoundedRectangle(cornerRadius: 14))
                        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityAddTraits(.isStaticText)
            }
            Spacer()
        }
        .allowsHitTesting(monitor.banner != nil)
    }
}
