import Foundation
import HealthKit

/// Talks to HealthKit and to the homelab's Amazfit bridge endpoint.
/// Writes both HRV (SDNN) and body temperature -- this app supersedes the
/// Shortcuts-only approach (which can't log HRV at all) now that we have
/// real HealthKit write access via a free personal-team Xcode signing.
final class HealthKitManager: ObservableObject {
    private let healthStore = HKHealthStore()

    // Change this if your Tailscale address ever changes.
    private let bridgeURL = URL(string: "http://100.69.176.109:8090/latest.json")!

    @Published var statusText: String = "Not synced yet."
    @Published var isSyncing: Bool = false

    private var hrvType: HKQuantityType {
        HKQuantityType.quantityType(forIdentifier: .heartRateVariabilitySDNN)!
    }

    private var tempType: HKQuantityType {
        HKQuantityType.quantityType(forIdentifier: .bodyTemperature)!
    }

    func requestAuthorization(completion: @escaping (Bool, String?) -> Void) {
        guard HKHealthStore.isHealthDataAvailable() else {
            completion(false, "Health data isn't available on this device.")
            return
        }
        let toWrite: Set<HKSampleType> = [hrvType, tempType]
        healthStore.requestAuthorization(toShare: toWrite, read: nil) { success, error in
            DispatchQueue.main.async {
                completion(success, error?.localizedDescription)
            }
        }
    }

    struct BridgeResponse: Decodable {
        struct HRV: Decodable {
            let hrv_sdnn_ms: Double?
            let sample_time_utc: String?
        }
        struct Temperature: Decodable {
            let approx_body_temp_c: Double?
            let sample_time_utc: String?
        }
        let hrv: HRV?
        let temperature: Temperature?
    }

    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private func parseDate(_ iso: String?) -> Date {
        guard let iso else { return Date() }
        // Bridge sends either with or without fractional seconds -- try both.
        if let d = isoFormatter.date(from: iso) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: iso) ?? Date()
    }

    func sync() {
        isSyncing = true
        statusText = "Fetching latest reading..."

        URLSession.shared.dataTask(with: bridgeURL) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                self.finish("Fetch failed: \(error.localizedDescription)")
                return
            }
            guard let data else {
                self.finish("Fetch failed: no data returned.")
                return
            }
            do {
                let parsed = try JSONDecoder().decode(BridgeResponse.self, from: data)
                self.writeSamples(parsed)
            } catch {
                self.finish("Couldn't parse bridge response: \(error.localizedDescription)")
            }
        }.resume()
    }

    private func writeSamples(_ parsed: BridgeResponse) {
        var samplesToSave: [HKQuantitySample] = []
        var parts: [String] = []

        if let hrv = parsed.hrv, let ms = hrv.hrv_sdnn_ms {
            let quantity = HKQuantity(unit: HKUnit.secondUnit(with: .milli), doubleValue: ms)
            let date = parseDate(hrv.sample_time_utc)
            let sample = HKQuantitySample(type: hrvType, quantity: quantity, start: date, end: date)
            samplesToSave.append(sample)
            parts.append(String(format: "HRV %.1fms", ms))
        }

        if let temp = parsed.temperature, let c = temp.approx_body_temp_c {
            let quantity = HKQuantity(unit: HKUnit.degreeCelsius(), doubleValue: c)
            let date = parseDate(temp.sample_time_utc)
            let sample = HKQuantitySample(type: tempType, quantity: quantity, start: date, end: date)
            samplesToSave.append(sample)
            parts.append(String(format: "Temp %.2f\u{00B0}C", c))
        }

        guard !samplesToSave.isEmpty else {
            finish("Bridge returned no usable readings.")
            return
        }

        healthStore.save(samplesToSave) { [weak self] success, error in
            guard let self else { return }
            if let error {
                self.finish("Health save failed: \(error.localizedDescription)")
            } else if success {
                let when = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
                self.finish("Synced " + parts.joined(separator: ", ") + " at \(when).")
            } else {
                self.finish("Health save reported failure with no error detail.")
            }
        }
    }

    private func finish(_ text: String) {
        DispatchQueue.main.async {
            self.statusText = text
            self.isSyncing = false
        }
    }
}
