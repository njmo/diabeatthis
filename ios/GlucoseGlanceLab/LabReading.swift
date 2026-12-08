import Foundation

// This isolated lab never reads Nightscout credentials or production glucose.
// The deterministic five-minute series makes missed renders observable.
struct LabReading: Codable, Hashable {
    let value: Int
    let measuredAt: Date
    // Only used by the explicit, local visual demonstration, never APNs or fixture input.
    let presentationHistory: [Int]?

    init(value: Int, measuredAt: Date, presentationHistory: [Int]? = nil) {
        self.value = value
        self.measuredAt = measuredAt
        self.presentationHistory = presentationHistory
    }

    static func synthetic(at now: Date = Date()) -> LabReading {
        let slot = Int(now.timeIntervalSince1970 / 300)
        return LabReading(value: 100 + (slot % 70),
                          measuredAt: Date(timeIntervalSince1970: Double(slot * 300)))
    }

    static func validatedSynthetic(value: Int, measuredAt: Date, now: Date = Date(), allowStale: Bool = false) -> LabReading? {
        let seconds = measuredAt.timeIntervalSince1970
        guard seconds > 0, seconds.truncatingRemainder(dividingBy: 300) == 0,
              value == synthetic(at: measuredAt).value,
              measuredAt <= now.addingTimeInterval(30),
              now.timeIntervalSince(measuredAt) < (allowStale ? 1800 : 420) else { return nil }
        return LabReading(value: value, measuredAt: measuredAt)
    }

    static func presentationDemo(_ mode: LabPresentationMode, at now: Date) -> LabReading {
        let time = synthetic(at: now).measuredAt
        let history: [Int]
        switch mode {
        case .timing: return synthetic(at: now)
        case .inRange: history = [128, 135, 141, 147, 152, 157, 164]
        case .above: history = [151, 158, 165, 176, 188, 196, 208]
        case .below: history = [102, 98, 90, 83, 75, 67, 58]
        }
        return LabReading(value: history.last!, measuredAt: time, presentationHistory: history)
    }

    // This is the deterministic laboratory series, not inferred clinical history.
    // No trend or delta is fabricated for an unexpected value.
    var syntheticHistory: [Int] {
        if let presentationHistory { return presentationHistory }
        guard measuredAt.timeIntervalSince1970 > 0,
              measuredAt.timeIntervalSince1970.truncatingRemainder(dividingBy: 300) == 0,
              value == Self.synthetic(at: measuredAt).value else { return [] }
        return (0...6).reversed().map {
            Self.synthetic(at: measuredAt.addingTimeInterval(-Double($0 * 300))).value
        }
    }

    var delta: Int? {
        let samples = syntheticHistory
        guard samples.count >= 2 else { return nil }
        return samples[samples.count - 1] - samples[samples.count - 2]
    }

    // Demo styling only. Production uses the source CGM trend and the user's
    // configured glucose ranges; these sample boundaries aren't medical advice.
    var displayRange: LabRange {
        if value < 70 { return .below }
        if value > 180 { return .above }
        return .inRange
    }

    var demoTrendSymbol: String? {
        guard let delta else { return nil }
        if delta > 5 { return "arrow.up.right" }
        if delta < -5 { return "arrow.down.right" }
        return "arrow.right"
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func fetch(at now: Date = Date()) async -> LabReading? {
        guard let raw = LabShared.defaults?.string(forKey: "fixtureURL"), !raw.isEmpty else {
            return .synthetic(at: now)
        }
        guard let url = URL(string: raw), url.scheme == "https", url.host != nil,
              url.path == "/glucose-lab", url.query == nil, url.user == nil,
              url.password == nil, url.fragment == nil else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 10
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url == url, data.count <= 1024,
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["synthetic"] as? Bool == true,
                  let slot = object["slot"] as? Int,
                  let value = object["value"] as? Int,
                  slot > 0, slot % 300 == 0,
                  value == 100 + ((slot / 300) % 70) else { return nil }
            let date = Date(timeIntervalSince1970: Double(slot))
            return validatedSynthetic(value: value, measuredAt: date)
        } catch { return nil }
    }

    var staleAt: Date { measuredAt.addingTimeInterval(420) }
    var hideAt: Date { measuredAt.addingTimeInterval(1800) }
}

enum LabPresentationMode: String, CaseIterable {
    case timing = "Timing experiment"
    case inRange = "Demo: in range"
    case above = "Demo: above range"
    case below = "Demo: below range"
}

enum LabRange: String {
    case inRange = "In range"
    case above = "Above"
    case below = "Below"
}

#if os(iOS)
import ActivityKit

struct LabActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let value: Int?
        let measuredAtSeconds: Int?
        let nonce: Int?
        init(value: Int? = nil, measuredAtSeconds: Int? = nil, nonce: Int? = nil) {
            self.value = value; self.measuredAtSeconds = measuredAtSeconds; self.nonce = nonce
        }
    }
    let name: String
    var cacheDriven: Bool? = nil
}
#endif

enum LabShared {
    static let suite = "group.pl.diabeatthis.glucose-lab"
    static var defaults: UserDefaults? { UserDefaults(suiteName: suite) }
    static func cachedSynthetic(now: Date = Date()) -> LabReading? {
        guard let defaults,
              (LabPresentationMode(rawValue: defaults.string(forKey: "presentationMode") ?? "") ?? .timing) == .timing,
              defaults.string(forKey: "lastSyntheticScope") == (defaults.string(forKey: "fixtureURL") ?? ""),
              let data = defaults.data(forKey: "lastSyntheticSample"),
              let cached = try? JSONDecoder().decode(LabReading.self, from: data),
              cached.presentationHistory == nil else { return nil }
        return LabReading.validatedSynthetic(value: cached.value, measuredAt: cached.measuredAt,
            now: now, allowStale: true)
    }
}
