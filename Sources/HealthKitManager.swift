import Foundation
import HealthKit

/// Talks to HealthKit and to the homelab's Amazfit bridge endpoint.
/// Writes both HRV (SDNN) and body temperature -- this app supersedes the
/// Shortcuts-only approach (which can't log HRV at all) now that we have
/// real HealthKit write access via a free personal-team Xcode signing.
///
/// Two flows:
/// - `sync()` -- "Sync Now" button. Pulls every intraday sample from the
///   last ~36h (`/today.json`) and writes all of them, not just the
///   single latest reading like the original version did.
/// - `backfill(days:)` -- "Import History" button. Pulls a much longer
///   window (`/backfill.json`) for a one-time import of readings that
///   were never in Apple Health. Checks existing HealthKit samples first
///   so re-running it doesn't create duplicates.
final class HealthKitManager: ObservableObject {
    private let healthStore = HKHealthStore()

    // Change this if your Tailscale address ever changes.
    private let bridgeBase = "http://100.69.176.109:8090"

    @Published var statusText: String = "Not synced yet."
    @Published var isSyncing: Bool = false
    @Published var isBackfilling: Bool = false
    @Published var backfillStatusText: String = ""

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
        healthStore.requestAuthorization(toShare: toWrite, read: [hrvType, tempType]) { success, error in
            DispatchQueue.main.async {
                completion(success, error?.localizedDescription)
            }
        }
    }

    // MARK: - Shared response shapes

    struct Sample: Decodable {
        let hrv_sdnn_ms: Double?
        let approx_body_temp_c: Double?
        let sample_time_utc: String
    }

    struct TodayResponse: Decodable {
        let range_hours: Double
        let hrv_samples: [Sample]
        let temperature_samples: [Sample]
    }

    struct BackfillResponse: Decodable {
        let range_days: Int
        let hrv_samples: [Sample]
        let temperature_samples: [Sample]
    }

    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private func parseDate(_ iso: String) -> Date? {
        if let d = isoFormatter.date(from: iso) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: iso)
    }

    // MARK: - Sync Now (whole day)

    func sync() {
        isSyncing = true
        statusText = "Fetching today's readings..."

        guard let url = URL(string: "\(bridgeBase)/today.json?hours=36") else {
            finishSync("Bad bridge URL.")
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30

        URLSession.shared.dataTask(with: request) { [weak self] data, _, error in
            guard let self else { return }
            if let error {
                self.finishSync("Fetch failed: \(error.localizedDescription)")
                return
            }
            guard let data else {
                self.finishSync("Fetch failed: no data returned.")
                return
            }
            do {
                let parsed = try JSONDecoder().decode(TodayResponse.self, from: data)
                // Dedup here too -- "Sync Now" is a manual button meant to
                // be tappable whenever, and without this, tapping it twice
                // in the same window would double-write the same readings.
                self.dedupAndWrite(
                    hrv: parsed.hrv_samples, temp: parsed.temperature_samples,
                    onError: { self.finishSync($0) }
                ) { hrvWritten, tempWritten, hrvSkipped, tempSkipped in
                    if hrvWritten == 0 && tempWritten == 0 {
                        self.finishSync(hrvSkipped + tempSkipped > 0 ? "Already up to date." : "No readings from the bridge.")
                    } else {
                        let when = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
                        self.finishSync("Synced \(hrvWritten) HRV + \(tempWritten) temp reading(s) at \(when).")
                    }
                }
            } catch {
                self.finishSync("Couldn't parse bridge response: \(error.localizedDescription)")
            }
        }.resume()
    }

    private func finishSync(_ text: String) {
        DispatchQueue.main.async {
            self.statusText = text
            self.isSyncing = false
        }
    }

    // MARK: - Historical backfill

    func backfill(days: Int) {
        isBackfilling = true
        backfillStatusText = "Fetching \(days) days of history..."

        guard let url = URL(string: "\(bridgeBase)/backfill.json?days=\(days)") else {
            finishBackfill("Bad bridge URL.")
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 120

        URLSession.shared.dataTask(with: request) { [weak self] data, _, error in
            guard let self else { return }
            if let error {
                self.finishBackfill("Fetch failed: \(error.localizedDescription)")
                return
            }
            guard let data else {
                self.finishBackfill("Fetch failed: no data returned.")
                return
            }
            do {
                let parsed = try JSONDecoder().decode(BackfillResponse.self, from: data)
                DispatchQueue.main.async {
                    self.backfillStatusText = "Got \(parsed.hrv_samples.count) HRV + \(parsed.temperature_samples.count) temp readings. Checking for duplicates..."
                }
                self.dedupAndWrite(
                    hrv: parsed.hrv_samples, temp: parsed.temperature_samples,
                    onProgress: { self.backfillStatusText = $0 },
                    onError: { self.finishBackfill($0) }
                ) { hrvWritten, tempWritten, hrvSkipped, tempSkipped in
                    self.finishBackfill(
                        "Imported \(hrvWritten) HRV + \(tempWritten) temp reading(s). "
                        + "Skipped \(hrvSkipped + tempSkipped) already in Health."
                    )
                }
            } catch {
                self.finishBackfill("Couldn't parse bridge response: \(error.localizedDescription)")
            }
        }.resume()
    }

    private func finishBackfill(_ text: String) {
        DispatchQueue.main.async {
            self.backfillStatusText = text
            self.isBackfilling = false
        }
    }

    /// Fetches existing sample start-dates for both types across the full
    /// range being imported, so a repeat backfill (or overlap with what
    /// Sync Now already wrote) doesn't create duplicate entries. Zepp
    /// sample times are minute-precision, so dedup compares at minute
    /// granularity rather than requiring an exact Date match.
    private func dedupAndWrite(
        hrv: [Sample], temp: [Sample],
        onProgress: @escaping (String) -> Void = { _ in },
        onError: @escaping (String) -> Void = { _ in },
        completion: @escaping (Int, Int, Int, Int) -> Void
    ) {
        let allDates = (hrv + temp).compactMap { parseDate($0.sample_time_utc) }
        guard let earliest = allDates.min() else {
            completion(0, 0, 0, 0)
            return
        }

        fetchExistingMinutes(type: hrvType, since: earliest) { existingHRVMinutes in
            self.fetchExistingMinutes(type: self.tempType, since: earliest) { existingTempMinutes in
                var hrvToWrite: [HKQuantitySample] = []
                var hrvSkipped = 0
                for s in hrv {
                    guard let ms = s.hrv_sdnn_ms, let date = self.parseDate(s.sample_time_utc) else { continue }
                    let minute = self.minuteKey(date)
                    if existingHRVMinutes.contains(minute) {
                        hrvSkipped += 1
                        continue
                    }
                    let quantity = HKQuantity(unit: HKUnit.secondUnit(with: .milli), doubleValue: ms)
                    hrvToWrite.append(HKQuantitySample(type: self.hrvType, quantity: quantity, start: date, end: date))
                }

                var tempToWrite: [HKQuantitySample] = []
                var tempSkipped = 0
                for s in temp {
                    guard let c = s.approx_body_temp_c, let date = self.parseDate(s.sample_time_utc) else { continue }
                    let minute = self.minuteKey(date)
                    if existingTempMinutes.contains(minute) {
                        tempSkipped += 1
                        continue
                    }
                    let quantity = HKQuantity(unit: HKUnit.degreeCelsius(), doubleValue: c)
                    tempToWrite.append(HKQuantitySample(type: self.tempType, quantity: quantity, start: date, end: date))
                }

                let toSave = hrvToWrite + tempToWrite
                guard !toSave.isEmpty else {
                    completion(0, 0, hrvSkipped, tempSkipped)
                    return
                }

                DispatchQueue.main.async {
                    onProgress("Writing \(toSave.count) new reading(s) to Health...")
                }

                self.healthStore.save(toSave) { success, error in
                    if success {
                        completion(hrvToWrite.count, tempToWrite.count, hrvSkipped, tempSkipped)
                    } else {
                        DispatchQueue.main.async {
                            onError("Health save failed: \(error?.localizedDescription ?? "unknown error")")
                        }
                    }
                }
            }
        }
    }

    private func minuteKey(_ date: Date) -> Int {
        Int((date.timeIntervalSince1970 / 60).rounded())
    }

    private func fetchExistingMinutes(type: HKQuantityType, since: Date, completion: @escaping (Set<Int>) -> Void) {
        let predicate = HKQuery.predicateForSamples(withStart: since.addingTimeInterval(-3600), end: Date(), options: .strictStartDate)
        let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, results, error in
            guard error == nil, let samples = results as? [HKQuantitySample] else {
                completion([])
                return
            }
            let minutes = Set(samples.map { Int(($0.startDate.timeIntervalSince1970 / 60).rounded()) })
            completion(minutes)
        }
        healthStore.execute(query)
    }

}
